import Foundation

/// A date on the calendar, independent of the time zone it is later shown in.
public struct CalendarDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(epochSeconds: Int, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents(
            [.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
        self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// `2026-10-16`, which also sorts by date.
    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public static func < (a: CalendarDay, b: CalendarDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

public struct SleepStage: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
        case light = 4
        case deep = 5
        case awake = 7
        case rem = 8
    }

    public let kind: Kind
    public let start: Int
    /// The first second after the stage, so `end - start` is its length.
    public let end: Int

    public init(kind: Kind, start: Int, end: Int) {
        self.kind = kind
        self.start = start
        self.end = end
    }
}

/// Everything the strap says about the sleep of one day (type 72).
///
/// The strap sends a day again whenever it changes its mind. The newest record replaces the older one completely:
/// a nap that is no longer there was withdrawn, and a day without any sleep is a record too.
public struct SleepRecord: Equatable, Sendable {
    public struct MainSleep: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let onBed: Int?
        public let offBed: Int?
        public let stages: [SleepStage]
        public let averageHeartRate: Int?
        /// The strap's own score, 1 to 100.
        public let score: Int?
        public let remMinutes: Int?
        public let lightMinutes: Int?
        public let deepMinutes: Int?
        public let awakeMinutes: Int?

        public init(
            start: Int, end: Int, onBed: Int?, offBed: Int?, stages: [SleepStage], averageHeartRate: Int?, score: Int?,
            remMinutes: Int?, lightMinutes: Int?, deepMinutes: Int?, awakeMinutes: Int?
        ) {
            self.start = start
            self.end = end
            self.onBed = onBed
            self.offBed = offBed
            self.stages = stages
            self.averageHeartRate = averageHeartRate
            self.score = score
            self.remMinutes = remMinutes
            self.lightMinutes = lightMinutes
            self.deepMinutes = deepMinutes
            self.awakeMinutes = awakeMinutes
        }
    }

    public struct Nap: Equatable, Sendable {
        public let stages: [SleepStage]
        public let start: Int
        public let end: Int

        public init(stages: [SleepStage], start: Int, end: Int) {
            self.stages = stages
            self.start = start
            self.end = end
        }
    }

    /// When the strap wrote the record.
    public let time: Int
    /// The day the sleep belongs to: the one it ended on.
    public let day: CalendarDay
    /// The strap's own time of that day, normally its local midnight.
    public let belongTime: Int
    public let version: Int
    public let mainSleep: MainSleep?
    public let naps: [Nap]

    public init(time: Int, day: CalendarDay, belongTime: Int, version: Int, mainSleep: MainSleep?, naps: [Nap]) {
        self.time = time
        self.day = day
        self.belongTime = belongTime
        self.version = version
        self.mainSleep = mainSleep
        self.naps = naps
    }

    /// Keeps the newest record of each day; of equally new ones, the later in the list. Sorted by day.
    public static func latestPerDay(_ records: [SleepRecord]) -> [SleepRecord] {
        Dictionary(records.map { ($0.day, $0) }) { old, new in new.time >= old.time ? new : old }
            .values.sorted { $0.day < $1.day }
    }
}

extension SleepRecord {
    static let wireSize = 594
    private static let maximumStages = 50
    /// Times are minutes from local midnight of the day before, so up to two days, one of them an hour longer.
    private static let minutes = 0...(49 * 60)

    /// Nil when the record contradicts itself. `reader` is just after the record's time.
    init?(time: Int, reader: inout ByteReader, timeZone: TimeZone) throws(ByteError) {
        self.time = time
        belongTime = Int(try reader.u32())
        guard HistoryLimits.isAfterFirstTime(belongTime) else { return nil }
        // Two hours of margin, as in Zepp, for a midnight taken with the offset of another season.
        let inDay = belongTime + 2 * 3600
        day = CalendarDay(epochSeconds: inDay, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let midnight = Int(
            calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(inDay))).timeIntervalSince1970)
        func resolve(_ minute: Int) -> Int? {
            Self.minutes.contains(minute) ? midnight + (minute - 1440) * 60 : nil
        }

        version = Int(try reader.u8())
        let mainFlag = try reader.u8()
        let start = resolve(Int(try reader.s16()))
        // Version 0 ends a minute early.
        let end = resolve(Int(try reader.s16()) + (version == 0 ? 1 : 0))
        let onBed = resolve(Int(try reader.s16()))
        let offBed = resolve(Int(try reader.s16()))
        let supportsREM = try reader.u8() == 1
        _ = try reader.u8()  // naps supported
        let napFlag = try reader.u8()
        let averageHeartRate = try reader.u8()
        let score = Int(try reader.u8())
        _ = try reader.bytes(1 + 60)  // summary of naps; their stages say the same
        let stageCount = Int(try reader.s8())
        _ = try reader.u8()  // number of nap stages, which Zepp ignores too

        func stages() throws(ByteError) -> [SleepStage?] {
            var slots: [SleepStage?] = []
            for _ in 0..<Self.maximumStages {
                let start = Int(try reader.s16())
                let stop = Int(try reader.s16())
                let kind = SleepStage.Kind(rawValue: try reader.u8())
                // `stop` is the last minute of the stage.
                if let kind, stop >= start, let from = resolve(start), let last = resolve(stop) {
                    slots.append(SleepStage(kind: kind, start: from, end: last + 60))
                } else {
                    slots.append(nil)
                }
            }
            return slots
        }
        let mainStages = try stages().prefix(max(0, stageCount)).compactMap(\.self)
        let napStages = try stages().compactMap(\.self)

        func length() throws(ByteError) -> Int? {
            let value = Int(try reader.s16())
            return (0...1440).contains(value) ? value : nil
        }
        let rem = try length()
        let light = try length()
        let deep = try length()
        let awake = try length()

        switch mainFlag {
        case 0: mainSleep = nil
        case 1:
            guard let start, let end, start < end else { return nil }
            mainSleep = MainSleep(
                start: start, end: end, onBed: onBed, offBed: offBed, stages: mainStages,
                averageHeartRate: HistoryLimits.heartRate(averageHeartRate),
                score: (1...100).contains(score) ? score : nil,
                remMinutes: supportsREM ? rem : nil, lightMinutes: light, deepMinutes: deep, awakeMinutes: awake)
        default: return nil
        }
        // Stages left over in a record that says there are no naps are not naps.
        let main = mainSleep
        naps =
            napFlag != 1
            ? []
            : Self.naps(from: napStages).filter { nap in
                main.map { nap.end <= $0.start || nap.start >= $0.end } ?? true
            }
    }

    /// Stages that follow each other without a break are one nap.
    private static func naps(from stages: [SleepStage]) -> [Nap] {
        var groups: [[SleepStage]] = []
        for stage in stages.sorted(by: { $0.start < $1.start }) {
            if let end = groups.last?.last?.end, stage.start <= end {
                groups[groups.count - 1].append(stage)
            } else {
                groups.append([stage])
            }
        }
        return groups.map { stages in
            Nap(stages: stages, start: stages[0].start, end: stages.map(\.end).max() ?? stages[0].end)
        }
    }
}
