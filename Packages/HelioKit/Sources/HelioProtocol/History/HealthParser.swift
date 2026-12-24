import Foundation

public struct ParsedHistory: Equatable, Sendable {
    public let records: HealthRecords
    /// Cursor for the next chunk of this type; nil ends the fetch. For `HistoryClient.fetch(onChunk:)`.
    public let nextCursor: Int?
    /// Records left out because they contradict themselves or have an impossible time. Not counted: records the
    /// strap never wrote and records without a value.
    public let skippedRecords: Int
    /// Bytes at the end that are not a whole record.
    public let droppedBytes: Int

    public init(records: HealthRecords, nextCursor: Int?, skippedRecords: Int, droppedBytes: Int) {
        self.records = records
        self.nextCursor = nextCursor
        self.skippedRecords = skippedRecords
        self.droppedBytes = droppedBytes
    }

    /// Some bytes were not understood, so the chunk is worth keeping as it came.
    public var isIncomplete: Bool {
        if case .unreadable = records { return true }
        return skippedRecords > 0 || droppedBytes > 0
    }
}

/// Reads chunks of health history. Never fails: what it cannot read comes back as `.unreadable`.
/// Ported from unstrap's `RecordParsers.kt` (MIT). Workout types (5, 6, 59, 70) are not its job.
public struct HealthParser: Sendable {
    private let chunk: HistoryChunk
    private let timeZone: TimeZone
    private let now: Int

    /// - Parameters:
    ///   - timeZone: The strap counts sleep from local midnight; this says whose.
    ///   - now: Records from later than a day after it are not believed.
    public static func parse(
        _ chunk: HistoryChunk, timeZone: TimeZone = .current, now: Date = .now
    ) -> ParsedHistory {
        let parser = HealthParser(chunk: chunk, timeZone: timeZone, now: Int(now.timeIntervalSince1970))
        do throws(UnreadableHistory.Reason) {
            return try parser.parse()
        } catch {
            return ParsedHistory(
                records: .unreadable(UnreadableHistory(reason: error, chunk: chunk)), nextCursor: nil,
                skippedRecords: 0, droppedBytes: 0)
        }
    }

    private typealias Reason = UnreadableHistory.Reason

    private var payload: [UInt8] { chunk.payload }
    private var firstTime: Int { chunk.firstRecordTime.epochSeconds }

    private func parse() throws(Reason) -> ParsedHistory {
        switch chunk.type {
        case .activity: try activity()
        case .activityExtended: try activityExtended()
        case .sleep: try sleep()
        case .secondHeartRate:
            try timed(size: 5) { reader, time throws(ByteError) in
                HistoryLimits.heartRate(try reader.u8()).map { SecondHeartRate(time: time, heartRate: $0) }
            }.result { .heartRate(Self.lastPerSecond($0)) }
        case .secondHeartRateV2: try secondHeartRateV2()
        case .hrvRMSSD:
            try timed(size: 6) { reader, time throws(ByteError) in
                let offset = HistoryLimits.utcOffset(try reader.s8())
                return HistoryLimits.rmssd(try reader.u8()).map {
                    HRVSample(time: time, utcOffset: offset, milliseconds: $0)
                }
            }.result(HealthRecords.hrvRMSSD)
        case .hrvSDNN:
            try timed(size: 9) { reader, time throws(ByteError) in
                let offset = HistoryLimits.utcOffset(try reader.s8())
                return HistoryLimits.sdnn(try reader.u32()).map {
                    HRVSample(time: time, utcOffset: offset, milliseconds: $0)
                }
            }.result(HealthRecords.hrvSDNN)
        case .restingHeartRate: try dailyHeartRate().result(HealthRecords.restingHeartRate)
        case .dailyMaxHeartRate: try dailyHeartRate().result(HealthRecords.dailyMaxHeartRate)
        case .restingHeartRateRealtime: try restingHeartRateRealtime()
        case .spo2Single: try spo2Single()
        case .spo2Sleep: try spo2Sleep()
        case .stressSingle:
            try timed(size: 5, wholeOnly: true) { reader, time throws(ByteError) in
                HistoryLimits.stress(try reader.u8()).map { StressSample(time: time, stress: $0, isAllDay: false) }
            }.result(HealthRecords.stress)
        case .stressAllDay:
            try minutes(size: 1) { reader, time throws(ByteError) in
                HistoryLimits.stress(try reader.u8()).map { StressSample(time: time, stress: $0, isAllDay: true) }
            }.result(HealthRecords.stress)
        case .skinTemperature: try skinTemperature()
        case .sleepBreathRate: try breathRate()
        case .pai: try pai()
        default: throw .unsupportedType
        }
    }

    // MARK: - Minutes

    private func activity() throws(Reason) -> ParsedHistory {
        // The Helio Strap sends 8 bytes; 4 is the other documented size.
        let size = chunk.recordSize ?? 8
        guard size == 4 || size == 8 else { throw .unknownLayout }
        return try minutes(size: size) { reader, time throws(ByteError) in
            ActivityMinute(
                time: time, rawMode: try reader.u8(), intensity: HistoryLimits.written(try reader.u8()),
                steps: HistoryLimits.written(try reader.u8()), heartRate: HistoryLimits.heartRate(try reader.u8()),
                rawSleep: reader.rest())
        }.result(HealthRecords.activity)
    }

    private func activityExtended() throws(Reason) -> ParsedHistory {
        try minutes(size: 12, wholeOnly: true) { reader, time throws(ByteError) in
            ActivityDetailMinute(
                time: time, version: Int(try reader.u8()), rawDistanceType: Int(try reader.u8()),
                floors: HistoryLimits.written(try reader.u8()),
                runDuration: HistoryLimits.written(try reader.u8()),
                fatBurnDuration: HistoryLimits.written(try reader.u8()),
                standDuration: HistoryLimits.written(try reader.u8()),
                walkDuration: HistoryLimits.written(try reader.u8()),
                sitDuration: HistoryLimits.written(try reader.u8()),
                steps: HistoryLimits.written(try reader.u8()),
                calories: HistoryLimits.written(try reader.u8()),
                distanceCentimetres: HistoryLimits.written(try reader.u16()))
        }.result(HealthRecords.activityExtended)
    }

    private func skinTemperature() throws(Reason) -> ParsedHistory {
        try minutes(size: 8) { reader, time throws(ByteError) in
            let ambient = HistoryLimits.ambientCelsius(try reader.s16())
            let skin = HistoryLimits.skinCelsius(try reader.s16())
            guard skin != nil || ambient != nil else { return nil }
            return SkinTemperatureMinute(time: time, skinCelsius: skin, ambientCelsius: ambient)
        }.result(HealthRecords.skinTemperature)
    }

    // MARK: - Records with their own time

    private func dailyHeartRate() throws(Reason) -> Batch<DailyHeartRate> {
        try timed(size: 6) { reader, time throws(ByteError) in
            let offset = HistoryLimits.utcOffset(try reader.s8())
            return HistoryLimits.heartRate(try reader.u8()).map {
                DailyHeartRate(time: time, utcOffset: offset, heartRate: $0)
            }
        }
    }

    private func restingHeartRateRealtime() throws(Reason) -> ParsedHistory {
        try timed(size: 8) { reader, time throws(ByteError) in
            let offset = HistoryLimits.utcOffset(try reader.s8())
            let heartRate = HistoryLimits.heartRate(try reader.u8())
            let baseline = HistoryLimits.heartRate(try reader.u8())
            let level = Int(try reader.u8())
            guard heartRate != nil || baseline != nil else { return nil }
            return RealtimeRestingHeartRate(
                time: time, utcOffset: offset, heartRate: heartRate, baseline: baseline, rawLevel: level)
        }.result(HealthRecords.restingHeartRateRealtime)
    }

    private func breathRate() throws(Reason) -> ParsedHistory {
        try timed(size: 8) { reader, time throws(ByteError) in
            let offset = HistoryLimits.utcOffset(try reader.s8())
            let rate = HistoryLimits.breathRate(try reader.u8())
            let noise = Int(try reader.u8())
            let channel = Int(try reader.u8())
            return rate.map {
                BreathRateSample(
                    time: time, utcOffset: offset, breathsPerMinute: $0, rawSignalToNoise: noise, rawChannel: channel)
            }
        }.result(HealthRecords.breathRate)
    }

    private func sleep() throws(Reason) -> ParsedHistory {
        var contradictory = 0
        let batch = try timed(size: SleepRecord.wireSize) { reader, time throws(ByteError) in
            let record = try SleepRecord(time: time, reader: &reader, timeZone: timeZone)
            if record == nil { contradictory += 1 }
            return record
        }
        return batch.result(alsoSkipped: contradictory) { .sleep(SleepRecord.latestPerDay($0)) }
    }

    // MARK: - SpO2

    private func spo2Single() throws(Reason) -> ParsedHistory {
        let layout = try spo2Layout()
        let size = layout.version == 2 ? 65 : 5
        return try timed(size: size, offset: layout.offset) { reader, time throws(ByteError) in
            let byte = try reader.u8()
            let samples = reader.rest().map(HistoryLimits.spo2)
            return HistoryLimits.spo2(byte & 0x7F).map {
                SpO2Reading(time: time, percent: $0, isAutomatic: byte & 0x80 != 0, precedingSamples: samples)
            }
        }.result(HealthRecords.spo2)
    }

    private func spo2Sleep() throws(Reason) -> ParsedHistory {
        let layout = try spo2Layout()
        let size = layout.version == 2 ? 30 : 6
        return try timed(size: size, offset: layout.offset) { reader, time throws(ByteError) in
            let percent = HistoryLimits.spo2(try reader.u8())
            let duration = Int(try reader.u8())
            let details = reader.rest()
            return percent.map {
                SleepSpO2Sample(time: time, percent: $0, rawDuration: duration, rawDetails: details)
            }
        }.result(HealthRecords.sleepSpO2)
    }

    /// Newer firmware puts a version byte before the records. The time of the first record is known, so its
    /// place tells which layout it is.
    private func spo2Layout() throws(Reason) -> (version: Int, offset: Int) {
        guard payload.contains(where: { $0 != 0xFF }) else { return (1, 0) }
        func isFirstTime(at offset: Int) -> Bool {
            guard let time = try? payload.u32(at: offset) else { return false }
            return abs(Int(time) - firstTime) <= 2 * 86_400
        }
        if isFirstTime(at: 0) { return (1, 0) }
        guard payload.count >= 5 else { throw .wrongLength }
        guard isFirstTime(at: 1) else { throw .unknownLayout }
        let version = Int(payload[0])
        guard version == 1 || version == 2 else { throw .unsupportedVersion(version) }
        return (version, 1)
    }

    // MARK: - Blocks of seconds

    /// Blocks `start u32, count u16, heart rate[count]`; 0xFF at the end of a block is padding.
    private func secondHeartRateV2() throws(Reason) -> ParsedHistory {
        var reader = ByteReader(payload)
        var samples: [SecondHeartRate] = []
        var writtenUntil: Int?
        var end: Int?
        var skipped = 0
        while reader.remaining >= 6 {
            let start: Int
            let values: [UInt8]
            do {
                start = Int(try reader.u32())
                let count = Int(try reader.u16())
                values = try reader.bytes(count)
            } catch {
                throw .wrongLength
            }
            if values.isEmpty { continue }
            guard isPlausible(start) else {
                skipped += 1
                continue
            }
            end = max(end ?? 0, start + values.count)
            guard let last = values.lastIndex(where: { $0 != 0xFF }) else { continue }
            writtenUntil = max(writtenUntil ?? 0, start + last + 1)
            for (index, value) in values[...last].enumerated() {
                if let heartRate = HistoryLimits.heartRate(value) {
                    samples.append(SecondHeartRate(time: start + index, heartRate: heartRate))
                }
            }
        }
        if end == nil, skipped > 0 { throw .implausibleTime }
        if end == nil, reader.position == 0, reader.remaining > 0 { throw .wrongLength }
        return ParsedHistory(
            records: .heartRate(Self.lastPerSecond(samples)),
            nextCursor: end.flatMap { cursor(writtenUntil: writtenUntil, end: $0) },
            skippedRecords: skipped, droppedBytes: reader.remaining)
    }

    /// A block sometimes repeats the first second of the next one; the later value is right.
    private static func lastPerSecond(_ samples: [SecondHeartRate]) -> [SecondHeartRate] {
        Dictionary(samples.map { ($0.time, $0) }) { $1 }.values.sorted { $0.time < $1.time }
    }

    // MARK: - PAI

    /// Whole records one after another, each starting with its version; a record grew at the end with each version.
    /// The strap sends every day since the cursor at once, although Zepp reads only the first one.
    private func pai() throws(Reason) -> ParsedHistory {
        var reader = ByteReader(payload)
        var records: [PAIRecord] = []
        var skipped = 0
        var dropped = 0
        while reader.remaining > 0 {
            let rest = reader.remaining
            let isFirst = reader.position == 0
            let version = Int(payload[reader.position])
            guard (1...5).contains(version) else {
                if isFirst { throw .unsupportedVersion(version) }
                dropped = rest
                break
            }
            do {
                let record = try Self.paiRecord(version: version, reader: &reader)
                if isPlausible(record.time) { records.append(record) } else { skipped += 1 }
            } catch {
                if isFirst { throw .wrongLength }
                dropped = rest
                break
            }
        }
        if records.isEmpty, skipped > 0 { throw .implausibleTime }
        return ParsedHistory(
            records: .pai(records), nextCursor: records.map(\.time).max().map { $0 + 1 }, skippedRecords: skipped,
            droppedBytes: dropped)
    }

    private static func paiRecord(version: Int, reader: inout ByteReader) throws(ByteError) -> PAIRecord {
        func scores(_ count: Int) throws(ByteError) -> [Double?] {
            var values: [Double?] = []
            for _ in 0..<count { values.append(HistoryLimits.pai(try reader.u32())) }
            return values
        }
        func zoneMinutes() throws(ByteError) -> Int? {
            let value = Int(try reader.u16())
            return value <= 1440 ? value : nil
        }
        func heartRate() throws(ByteError) -> Int? {
            UInt8(exactly: try reader.u16()).flatMap(HistoryLimits.heartRate)
        }

        _ = try reader.u8()
        let time = Int(try reader.u32())
        let quarters = Int8(exactly: Int32(bitPattern: try reader.u32()))
        let activityScores = try scores(7)
        let zones = try scores(3)
        let minutes = [try zoneMinutes(), try zoneMinutes(), try zoneMinutes()]
        let totals = try scores(2)
        let resting = try heartRate()
        let maximum = try heartRate()
        let index = Int(try reader.u8())
        let type = Int(try reader.u8())
        let nextScores = version >= 2 ? try scores(7) : []
        let gender = version >= 4 ? HistoryLimits.written(try reader.u8()) : nil
        let age = version >= 4 ? Int(try reader.u8()) : nil
        var limits: [Int?] = [nil, nil, nil]
        if version >= 5 { limits = try reader.bytes(3).map(HistoryLimits.heartRate) }
        func zone(_ index: Int) -> PAIRecord.Zone {
            PAIRecord.Zone(pai: zones[index], minutes: minutes[index], limit: limits[index])
        }
        return PAIRecord(
            time: time, version: version, utcOffset: quarters.flatMap(HistoryLimits.utcOffset),
            activityScores: activityScores, nextActivityScores: nextScores,
            low: zone(0), medium: zone(1), high: zone(2), daily: totals[0], total: totals[1],
            restingHeartRate: resting, maxHeartRate: maximum, rawIndex: index, rawType: type,
            rawGender: gender, age: age.flatMap { (1...120).contains($0) ? $0 : nil })
    }

    // MARK: - Fixed-size records

    private struct Batch<Record> {
        var records: [Record] = []
        var nextCursor: Int?
        var skipped = 0
        var dropped = 0

        func result(alsoSkipped: Int = 0, _ wrap: ([Record]) -> HealthRecords) -> ParsedHistory {
            ParsedHistory(
                records: wrap(records), nextCursor: nextCursor, skippedRecords: skipped + alsoSkipped,
                droppedBytes: dropped)
        }
    }

    private func isPlausible(_ time: Int) -> Bool {
        HistoryLimits.isAfterFirstTime(time) && time <= now + HistoryLimits.clockTolerance
    }

    /// Splits the payload into records of `size` bytes, without the ones the strap never wrote (all 0xFF).
    private func slices(
        size: Int, offset: Int = 0, wholeOnly: Bool
    ) throws(Reason) -> (records: [(index: Int, bytes: [UInt8])], count: Int, dropped: Int) {
        let length = payload.count - offset
        let dropped = length % size
        // A first record that is cut off means there is nothing to read.
        if dropped != 0, wholeOnly || length < size { throw .wrongLength }
        let count = length / size
        var records: [(index: Int, bytes: [UInt8])] = []
        for index in 0..<count {
            let start = offset + index * size
            let bytes = payload[start..<start + size]
            if bytes.contains(where: { $0 != 0xFF }) { records.append((index, Array(bytes))) }
        }
        return (records, count, dropped)
    }

    /// Records a minute apart, counted from the chunk's time. `read` returns nil for a record without data.
    private func minutes<Record>(
        size: Int, wholeOnly: Bool = false, read: (inout ByteReader, Int) throws(ByteError) -> Record?
    ) throws(Reason) -> Batch<Record> {
        let slices = try slices(size: size, wholeOnly: wholeOnly)
        guard slices.count > 0 else { return Batch() }
        guard isPlausible(firstTime) else { throw .implausibleTime }
        var batch = Batch<Record>(dropped: slices.dropped)
        var writtenUntil: Int?
        for (index, bytes) in slices.records {
            let time = firstTime + index * 60
            guard isPlausible(time) else {
                batch.skipped += 1
                continue
            }
            writtenUntil = time + 60
            var reader = ByteReader(bytes)
            do {
                if let record = try read(&reader, time) { batch.records.append(record) }
            } catch {
                throw .wrongLength
            }
        }
        batch.nextCursor = cursor(writtenUntil: writtenUntil, end: firstTime + slices.count * 60)
        return batch
    }

    /// Where to continue a series of minutes or seconds. Not after the empty places at its end: the strap may
    /// fill them in later. A chunk with nothing in it is passed over once it is old, or it would block the type.
    private func cursor(writtenUntil: Int?, end: Int) -> Int? {
        if let writtenUntil { return writtenUntil }
        let next = min(end, now - HistoryLimits.lateMinutes)
        return next > firstTime ? next : nil
    }

    /// Records that start with their own time (u32). The next cursor is a second after the latest one.
    private func timed<Record>(
        size: Int, offset: Int = 0, wholeOnly: Bool = false,
        read: (inout ByteReader, Int) throws(ByteError) -> Record?
    ) throws(Reason) -> Batch<Record> {
        let slices = try slices(size: size, offset: offset, wholeOnly: wholeOnly)
        var batch = Batch<Record>(dropped: slices.dropped)
        for (_, bytes) in slices.records {
            var reader = ByteReader(bytes)
            do {
                let time = Int(try reader.u32())
                guard isPlausible(time) else {
                    batch.skipped += 1
                    continue
                }
                batch.nextCursor = max(batch.nextCursor ?? 0, time + 1)
                if let record = try read(&reader, time) { batch.records.append(record) }
            } catch {
                throw .wrongLength
            }
        }
        if batch.nextCursor == nil, batch.skipped > 0 { throw .implausibleTime }
        return batch
    }
}
