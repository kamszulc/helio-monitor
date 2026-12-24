/// Reads workout history. Ported from unstrap's `Workouts.kt` and `RecordParsers.kt` (MIT); layouts are in its
/// docs/protocol/02 §3.11-3.13.
extension HistoryChunk {
    /// Type 5 and 59 bring one workout per chunk, so the next one starts after this chunk's time. It does not
    /// depend on the content, so it also gets past a chunk that cannot be read.
    public var cursorAfterWorkout: Int { firstRecordTime.epochSeconds + 1 }
}

extension WorkoutSummary {
    private static let protobufVersion: UInt16 = 0x8000

    public init(_ chunk: HistoryChunk) throws(WorkoutParseError) {
        guard chunk.payload.count > 2, let version = try? chunk.payload.u16(at: 0) else { throw .truncated }
        guard version == Self.protobufVersion else { throw .unsupportedVersion(Int(version)) }
        let message = try ProtobufMessage(Array(chunk.payload.dropFirst(2)))
        guard let type = message.message(3), let sport = type.integer(1) else { throw .noSportType }
        let times = message.message(7)
        let heartRate = message.message(19)
        let other = message.message(21)

        startTime = Valid.positive(message.message(2)?.integer(1)) ?? chunk.firstRecordTime.epochSeconds
        utcOffset = chunk.firstRecordTime.utcOffset
        sportType = sport
        sportSubtype = type.integer(2)
        totalSeconds = times?.integer(1)
        exerciseSeconds = times?.integer(2)
        calories = message.message(16)?.integer(1)
        averageHeartRate = Valid.heartRate(heartRate?.integer(1))
        maximumHeartRate = Valid.heartRate(heartRate?.integer(2))
        minimumHeartRate = Valid.heartRate(heartRate?.integer(3))
        aerobicTrainingEffect = Valid.trainingEffect(other?.float(4))
        anaerobicTrainingEffect = Valid.trainingEffect(other?.float(5))
        trainingLoad = other?.integer(6)
        vo2Max = Valid.positive(other?.integer(7))
        steps = message.message(11)?.integer(4)
    }
}

extension WorkoutDetail {
    private enum Tag {
        static let time = 1
        static let event = 4
        static let heartRate = 8
    }

    /// A stream of `tag, length, value` nodes. A time node sets the base that offsets after it are added to.
    public init(_ chunk: HistoryChunk) throws(WorkoutParseError) {
        var heartRate: [HeartRate] = []
        var events: [Event] = []
        do {
            var reader = ByteReader(chunk.payload)
            var base: Int?
            while reader.remaining > 0 {
                let tag = try Self.tag(&reader)
                let value = try reader.bytes(Self.length(&reader))
                switch tag {
                case Tag.time:
                    // Four unknown bytes, then epoch milliseconds. Without a real time, what follows has none either.
                    base = (try? value.u64(at: 4)).flatMap(Valid.milliseconds)
                case Tag.heartRate:
                    guard let base, value.count >= 3 else { break }
                    guard let bpm = Valid.heartRate(Int(try value.u8(at: 2))) else { break }
                    heartRate.append(HeartRate(time: base + Int(try value.u16(at: 0)), bpm: bpm))
                case Tag.event:
                    guard let base, value.count >= 4 else { break }
                    events.append(Event(time: base + Int(try value.u16(at: 0)), code: Int(try value.u16(at: 2))))
                default: break
                }
            }
        } catch let error as WorkoutParseError {
            throw error
        } catch {
            throw .truncated
        }
        self.heartRate = heartRate.sorted { $0.time < $1.time }
        self.events = events.sorted { $0.time < $1.time }
    }

    /// One byte, or more when its low five bits are all set; the last one has bit 7 clear.
    private static func tag(_ reader: inout ByteReader) throws -> Int {
        let first = try reader.u8()
        guard first & 0x1F == 0x1F else { return Int(first & 0x1F) }
        var tag = Int(first & 0x7F)
        for shift in [8, 16, 24] {
            let byte = try reader.u8()
            tag |= Int(byte & 0x7F) << shift
            if byte < 0x80 { return tag }
        }
        throw WorkoutParseError.malformed
    }

    /// One byte, or with bit 7 set the number of big-endian bytes that hold the length.
    private static func length(_ reader: inout ByteReader) throws -> Int {
        let first = try reader.u8()
        guard first & 0x80 != 0 else { return Int(first) }
        let count = Int(first & 0x7F)
        guard count <= 3 else { throw WorkoutParseError.malformed }
        return try reader.bytes(count).reduce(0) { $0 << 8 | Int($1) }
    }
}

extension WorkoutEffect {
    public init(_ chunk: HistoryChunk) throws(WorkoutParseError) {
        guard !chunk.payload.isEmpty else { throw .truncated }
        let message = try ProtobufMessage(chunk.payload)
        endTime = Valid.positive(message.integer(26)) ?? chunk.firstRecordTime.epochSeconds
        userMaximumHeartRate = Valid.heartRate(message.integer(4))
        epoc = Valid.notNegative(message.float(6))
        // The strap sends 0 until it has an estimate.
        vo2Max = message.float(7).flatMap { $0 > 0 ? $0 : nil }
        aerobicTrainingEffect = Valid.trainingEffect(message.float(8))
        anaerobicTrainingEffect = Valid.trainingEffect(message.float(9))
        recoveryMinutes = message.integer(11)
        weeklyTrainingLoad = Valid.notNegative(message.float(15))
        monthlyTrainingLoad = Valid.notNegative(message.float(16))
        if let low = message.integer(12), let high = message.integer(13), high > 0, low <= high {
            optimalTrainingLoad = low...high
        } else {
            optimalTrainingLoad = nil
        }
        lastValidVO2Max = Valid.positive(message.integer(21))
    }
}

extension WorkoutRecovery {
    /// Blocks of `workout start u32, count u32, heart rate u8 × count`. A block that is cut off ends the list and
    /// `nextCursor` asks for it again; when it is the first one, this throws.
    public static func parse(
        _ chunk: HistoryChunk
    ) throws(WorkoutParseError) -> (records: [WorkoutRecovery], nextCursor: Int) {
        var reader = ByteReader(chunk.payload)
        var records: [WorkoutRecovery] = []
        var lastStart: Int?
        while let start = try? reader.u32(), let count = try? reader.u32(), let values = try? reader.bytes(Int(count)) {
            lastStart = Int(start)
            guard start > 0 else { continue }
            let heartRate = values.map { Valid.heartRate(Int($0)) }
            if heartRate.contains(where: { $0 != nil }) {
                records.append(WorkoutRecovery(workoutStartTime: Int(start), heartRate: heartRate))
            }
        }
        guard let lastStart else { throw .truncated }
        return (records, max(lastStart, chunk.firstRecordTime.epochSeconds) + 1)
    }
}

/// A value outside its possible range is no data.
private enum Valid {
    static func heartRate(_ value: Int?) -> Int? { value.flatMap { (30...220).contains($0) ? $0 : nil } }
    static func trainingEffect(_ value: Double?) -> Double? { value.flatMap { (0...5).contains($0) ? $0 : nil } }
    static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
    static func notNegative(_ value: Double?) -> Double? { value.flatMap { $0 >= 0 ? $0 : nil } }

    /// Epoch milliseconds that fit the strap's 32-bit seconds.
    static func milliseconds(_ value: UInt64) -> Int? {
        (1...UInt64(UInt32.max) * 1000).contains(value) ? Int(value) : nil
    }
}
