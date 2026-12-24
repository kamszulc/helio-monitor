/// Training load split by how hard the heart worked.
public struct LoadParts: Equatable, Codable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        /// Below 60% of the heart-rate reserve: light and moderate effort by ACSM.
        case lowAerobic
        /// 60% to 85%.
        case highAerobic
        /// From 85%, about where the second threshold lies. With a usual resting and maximum heart rate this is
        /// close to the start of the fifth zone.
        case anaerobic

        static let highAerobicShare = 0.60
        static let anaerobicShare = 0.85

        /// - Parameter share: Of the heart-rate reserve. A limit belongs to the harder kind.
        init(share: Double) {
            self =
                share >= Self.anaerobicShare
                ? .anaerobic : share >= Self.highAerobicShare ? .highAerobic : .lowAerobic
        }
    }

    public private(set) var lowAerobic = 0.0
    public private(set) var highAerobic = 0.0
    public private(set) var anaerobic = 0.0

    public init() {}

    public subscript(kind: Kind) -> Double {
        switch kind {
        case .lowAerobic: lowAerobic
        case .highAerobic: highAerobic
        case .anaerobic: anaerobic
        }
    }

    public var total: Double { lowAerobic + highAerobic + anaerobic }

    mutating func add(_ load: Double, to kind: Kind) {
        switch kind {
        case .lowAerobic: lowAerobic += load
        case .highAerobic: highAerobic += load
        case .anaerobic: anaerobic += load
        }
    }

    static func + (a: Self, b: Self) -> Self {
        var sum = a
        for kind in Kind.allCases { sum.add(b[kind], to: kind) }
        return sum
    }
}

/// The load of one training within one day. Records with a short break between them are one training.
public struct MeasuredTraining: Equatable, Codable, Sendable {
    /// Moderate effort by ACSM; the same share tells a training from everyday movement in `StrapTrainings`.
    static let effortShare = 0.40

    /// UTC epoch seconds, `end` is exclusive.
    public let start: Int
    public let end: Int
    /// As TRIMP.
    public internal(set) var load = LoadParts()
    /// Minutes of at least moderate effort.
    public internal(set) var effortMinutes = 0

    init(start: Int, end: Int, load: LoadParts = LoadParts(), effortMinutes: Int = 0) {
        self.start = start
        self.end = end
        self.load = load
        self.effortMinutes = effortMinutes
    }

    mutating func addMinute(at heartRate: Double, reserve: HeartRateReserve) {
        let share = reserve.share(at: heartRate)
        load.add(reserve.trimpPerMinute(at: heartRate), to: LoadParts.Kind(share: share))
        if share >= Self.effortShare { effortMinutes += 1 }
    }

    /// The times of the trainings within `day`, still without load.
    static func periods(of workouts: [WorkoutInput], in day: Range<Int>) -> [Self] {
        merged(
            workouts.map { Self(start: max($0.start, day.lowerBound), end: min($0.end, day.upperBound)) }
                .filter { $0.start < $0.end })
    }

    /// Puts together what a short break or midnight cut in two. In order of time.
    static func merged(_ trainings: [Self]) -> [Self] {
        trainings.sorted { $0.start < $1.start }.reduce(into: []) { merged, next in
            guard let last = merged.last, next.start - last.end <= StrapTrainings.Rules.longestPause else {
                return merged.append(next)
            }
            merged[merged.count - 1] = Self(
                start: last.start, end: max(last.end, next.end), load: last.load + next.load,
                effortMinutes: last.effortMinutes + next.effortMinutes)
        }
    }
}

/// What the trainings of the last four weeks were made of, and what there was little of. Our own rules: unstrap has
/// no such result.
public struct LoadFocus: Equatable, Codable, Sendable {
    public static let days = 28
    public static let minimumWornDays = 7
    public static let minimumTrainingDays = 3

    public enum Withheld: Equatable, Codable, Sendable {
        /// Without it nothing can be called easy or hard.
        case noMaximumHeartRate
        case tooFewDays(have: Int, need: Int)
        case tooFewTrainingDays(have: Int, need: Int)
    }

    public let day: DayNumber
    /// TRIMP of trainings, without everyday movement. Known also when the result is withheld.
    public let load: LoadParts
    public let wornDays: Int
    public let trainingDays: Int
    /// Kinds with less than their `minimumShare`, the one that lacks most first. Empty when withheld.
    public let missing: [LoadParts.Kind]
    public let withheld: Withheld?

    /// `loads` holds one load per day, in any order. Looks at `day` and the 27 days before it.
    /// - Parameter hasMaximumHeartRate: Whether it is known on `day`.
    public init(on day: DayNumber, loads: [DailyLoad], hasMaximumHeartRate: Bool = true) {
        self.day = day
        let recent = loads.filter { $0.day <= day && $0.day > day - Self.days }
        let load = recent.flatMap(\.trainings).reduce(LoadParts()) { $0 + $1.load }
        self.load = load
        wornDays = recent.count(where: \.isWorn)
        trainingDays = recent.count { $0.trainings.contains { $0.load.total > 0 } }
        withheld =
            !hasMaximumHeartRate && recent.isEmpty
            ? .noMaximumHeartRate
            : wornDays < Self.minimumWornDays
                ? .tooFewDays(have: wornDays, need: Self.minimumWornDays)
                : trainingDays < Self.minimumTrainingDays
                    ? .tooFewTrainingDays(have: trainingDays, need: Self.minimumTrainingDays) : nil
        func shortfall(_ kind: LoadParts.Kind) -> Double { kind.minimumShare - load[kind] / load.total }
        missing =
            withheld != nil
            ? [] : LoadParts.Kind.allCases.filter { shortfall($0) > 0 }.sorted { shortfall($0) > shortfall($1) }
    }

    /// 0 to 1. Nil when withheld.
    public func share(of kind: LoadParts.Kind) -> Double? {
        withheld == nil ? load[kind] / load.total : nil
    }
}

extension LoadParts.Kind {
    /// The least share of the load that is not called missing. Of the load, not of the time: a hard minute counts for
    /// several easy ones, so 40% of the load is already well over half of the time.
    public var minimumShare: Double {
        switch self {
        case .lowAerobic: 0.40
        case .highAerobic: 0.20
        case .anaerobic: 0.10
        }
    }
}
