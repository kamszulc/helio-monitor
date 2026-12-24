import Foundation

/// How last night compares with the user's own usual nights, 0-100 (unstrap `calculations.md` §5). 80 is a usual
/// night. The score follows from what is public here: `usualScore` plus every `impact`, rounded, then `limit`.
public struct Recovery: Equatable, Codable, Sendable {
    public static let usualScore = 80
    /// Earlier valid nights needed for a score, and for a score without the "learning" label.
    public static let minimumNights = Baseline.minimumCount
    public static let fullNights = 14

    enum Rules {
        /// A signal scored below `lowSignal` limits the result to its score plus `lowSignalMargin`.
        static let lowSignal = 40
        static let lowSignalMargin = 30
        static let alertLimit = 54
        static let slope = 1.19
        static let tonightShare = 0.4
        static let weekDays = 7
        static let minimumWeekNights = 3
        static let freeDebt = 60.0
        static let worstDebt = 360.0
        static let freeLoadRatio = 1.5
        static let pointsPerLoadRatio = 25.0
        static let lowestLoadScore = 30.0
        static let freeOxygenDrop = 1.0
        static let pointsPerOxygenPercent = 25.0
        static let pointsPerNightPercent = 1.2
        static let lowestTimingScore = 40.0
    }

    public enum Phase: String, Codable, Sendable {
        /// 0-6 earlier valid nights: no score.
        case collecting
        /// 7-13: a score that may still change its mind about what is usual.
        case learning
        case full

        init(nights: Int) {
            self = nights < minimumNights ? .collecting : nights < fullNights ? .learning : .full
        }
    }

    public enum Withheld: Equatable, Codable, Sendable {
        case tooFewNights(have: Int, need: Int)
        /// No sleep was recorded.
        case noNight
        /// Too little was measured during the night.
        case nightNotValid(Set<Night.Shortfall>)
        /// The night is valid, but nothing can be compared for HRV and resting heart rate.
        case noMainSignal
    }

    /// Why the result is lower than its contributors make it.
    public struct Limit: Equatable, Codable, Sendable {
        public enum Reason: Equatable, Codable, Sendable {
            case lowSignal(Contributor.Kind)
            case alert
        }

        public let score: Int
        public let reason: Reason
    }

    public struct Contributor: Equatable, Codable, Sendable {
        /// In the order they are shown.
        public enum Kind: String, CaseIterable, Codable, Sendable {
            case hrv
            case restingHeartRate
            case sleep
            case sleepBalance
            case skinTemperature
            case breathingRate
            case previousLoad
            case bloodOxygen
            case lowestHeartRateTiming

            /// Percent of the score when nothing is missing. The timing of the lowest heart rate is only shown.
            public var weight: Int {
                switch self {
                case .hrv: 30
                case .restingHeartRate: 22
                case .sleep: 16
                case .sleepBalance: 12
                case .skinTemperature: 6
                case .breathingRate: 4
                case .previousLoad: 4
                case .bloodOxygen: 3
                case .lowestHeartRateTiming: 0
                }
            }

            /// Whether a very low score of this one limits the result. Blood oxygen at the wrist is too inexact.
            var canLimit: Bool {
                switch self {
                case .hrv, .restingHeartRate, .skinTemperature, .breathingRate: true
                case .sleep, .sleepBalance, .previousLoad, .bloodOxygen, .lowestHeartRateTiming: false
                }
            }
        }

        public enum Missing: Equatable, Codable, Sendable {
            case notMeasured
            case nightNotValid
            /// Nights, or worn days for the load.
            case tooLittleHistory(have: Int, need: Int)
        }

        public let kind: Kind
        /// Last night's value: ms, bpm, minutes asleep, minutes of debt, °C, breaths per minute, yesterday's load,
        /// % and % of the night gone. May be known without a score.
        public let value: Double?
        /// What it is compared with, in the same unit: the usual value, the sleep need or the usual load.
        public let usual: Double?
        /// 0-100, nil when `missing` says why.
        public let score: Int?
        public let missing: Missing?
        /// Points this one adds to or takes from `usualScore`. Nil without a result.
        public internal(set) var impact: Double?
    }

    public let day: DayNumber
    public let phase: Phase
    /// Earlier valid nights the comparison is made with.
    public let baselineNights: Int
    /// Valid nights in the 7-day HRV average, nil when there are too few for one. Below 5 it is a rough average.
    public let weekNights: Int?
    /// All of them, in the order of `Contributor.Kind`.
    public let contributors: [Contributor]
    /// Nil when the night could not be judged.
    public let signals: SignalState?
    /// Set only when it lowered the result.
    public let limit: Limit?
    public let score: Int?
    /// Why there is no score.
    public let withheld: Withheld?

    public func contributor(_ kind: Contributor.Kind) -> Contributor? {
        contributors.first { $0.kind == kind }
    }

    init(_ morning: Morning) {
        day = morning.day
        baselineNights = morning.baselineNights
        phase = Phase(nights: morning.baselineNights)
        weekNights = morning.weekHRV?.nights
        signals = morning.signals

        var contributors = Contributor.Kind.allCases.map(morning.contributor)
        let scored = contributors.filter { $0.score != nil }
        let hasMainSignal = scored.contains { $0.kind == .hrv || $0.kind == .restingHeartRate }
        if phase == .collecting {
            withheld = .tooFewNights(have: baselineNights, need: Self.minimumNights)
        } else if let night = morning.night {
            withheld = !night.isValid ? .nightNotValid(night.shortfalls) : hasMainSignal ? nil : .noMainSignal
        } else {
            withheld = .noNight
        }
        guard withheld == nil else {
            self.contributors = contributors
            limit = nil
            score = nil
            return
        }

        let weights = scored.reduce(0) { $0 + $1.kind.weight }
        let points = scored.reduce(0) { $0 + $1.kind.weight * ($1.score ?? 0) }
        for index in contributors.indices {
            contributors[index].impact = contributors[index].score.map {
                Double(contributors[index].kind.weight * ($0 - Self.usualScore)) / Double(weights)
            }
        }
        self.contributors = contributors

        let average = Int((Double(points) / Double(weights)).rounded())
        limit = Self.limit(on: average, scored: scored, signals: signals)
        score = limit?.score ?? average
    }

    /// What the score would be if yesterday's load were not part of it, for results that count load on their own.
    var scoreWithoutLoad: Int? {
        guard score != nil else { return nil }
        let scored = contributors.filter { $0.score != nil && $0.kind != .previousLoad }
        let weights = scored.reduce(0) { $0 + $1.kind.weight }
        guard weights > 0 else { return nil }
        let points = scored.reduce(0) { $0 + $1.kind.weight * ($1.score ?? 0) }
        let average = Int((Double(points) / Double(weights)).rounded())
        return Self.limit(on: average, scored: scored, signals: signals)?.score ?? average
    }

    /// The lowest limit, if it is below `average`.
    private static func limit(on average: Int, scored: [Contributor], signals: SignalState?) -> Limit? {
        var limits = scored.compactMap { contributor in
            contributor.score.flatMap { score in
                contributor.kind.canLimit && score < Rules.lowSignal
                    ? Limit(score: score + Rules.lowSignalMargin, reason: .lowSignal(contributor.kind)) : nil
            }
        }
        if signals == .alert { limits.append(Limit(score: Rules.alertLimit, reason: .alert)) }
        return limits.min { $0.score < $1.score }.flatMap { $0.score < average ? $0 : nil }
    }
}

/// Everything recovery is worked out from. Build it once and ask for as many mornings as needed; a past morning
/// gives what it showed then. A morning looks back 120 days: 60 for its baselines, and 60 more to judge those nights.
public struct RecoveryHistory: Sendable {
    /// One per day, none in the Watch or Alert state.
    let usualNights: [Night]
    let nights: [Night]
    let signals: [DayNumber: SignalState]
    let naps: [DayNumber: Int]
    let loads: [DailyLoad]
    let sleepNeed: Int

    /// `nights` and `loads` hold one entry per day, in any order. `naps` are minutes by the day they were taken on,
    /// `sleepNeed` comes from `SleepNeed`.
    public init(nights: [Night], naps: [DayNumber: Int] = [:], loads: [DailyLoad] = [], sleepNeed: Int) {
        let signals = SignalWatch(nights: nights).states
        self.nights = nights
        self.signals = signals
        usualNights = nights.filter { (signals[$0.day] ?? .usual) == .usual }
        self.naps = naps
        self.loads = loads
        self.sleepNeed = sleepNeed
    }

    public func recovery(on day: DayNumber) -> Recovery {
        Recovery(Morning(day: day, history: self))
    }
}

/// The values of one morning and how each of them scores.
struct Morning {
    private typealias Rules = Recovery.Rules
    typealias Contributor = Recovery.Contributor

    let day: DayNumber
    let night: Night?
    let baselineNights: Int
    let signals: SignalState?
    /// Mean ln(RMSSD) of the last 7 days, tonight included.
    let weekHRV: (average: Double, nights: Int)?
    private let history: RecoveryHistory

    init(day: DayNumber, history: RecoveryHistory) {
        self.day = day
        self.history = history
        night = history.nights.first { $0.day == day }
        signals = history.signals[day]
        baselineNights = max(
            NightSignal.hrv.history(before: day, in: history.usualNights).count,
            NightSignal.restingHeartRate.history(before: day, in: history.usualNights).count)
        let week = history.nights.filter { $0.day <= day && $0.day > day - Rules.weekDays }
            .compactMap(NightSignal.hrv.value(of:))
        weekHRV =
            week.count >= Rules.minimumWeekNights ? Statistics.mean(week).map { ($0, week.count) } : nil
    }

    func contributor(_ kind: Contributor.Kind) -> Contributor {
        switch kind {
        case .hrv:
            compared(kind, .hrv, shown: night?.rmssd, unit: exp) { value, baseline in
                let tonight = baseline.zScore(value)
                let z =
                    weekHRV.map {
                        Rules.tonightShare * tonight + (1 - Rules.tonightShare) * baseline.zScore($0.average)
                    } ?? tonight
                return Self.score(z)
            }
        case .restingHeartRate:
            compared(kind, .restingHeartRate, shown: night?.restingHeartRate) { Self.score(-$1.zScore($0)) }
        case .skinTemperature:
            compared(kind, .skinTemperature, shown: night?.skinTemperature) { Self.score(-abs($1.zScore($0))) }
        case .breathingRate:
            compared(kind, .breathingRate, shown: night?.breathingRate) { Self.score(-abs($1.zScore($0))) }
        case .bloodOxygen:
            compared(kind, .bloodOxygen, shown: night?.bloodOxygen) { value, baseline in
                let drop = max(0, baseline.center - value - Rules.freeOxygenDrop)
                return 100 - Rules.pointsPerOxygenPercent * drop
            }
        case .sleep:
            result(
                kind, value: night?.minutesAsleep.map(Double.init), usual: Double(history.sleepNeed),
                score: night?.sleepScore(need: history.sleepNeed))
        case .sleepBalance: sleepBalance
        case .previousLoad: previousLoad
        case .lowestHeartRateTiming: lowestHeartRateTiming
        }
    }

    /// z → 0-100: 0 gives 80, +1 gives 93, -1 gives 55, all after the dead zone.
    static func score(_ zScore: Double) -> Double {
        let usual = Double(Recovery.usualScore)
        let odds = log(usual / (100 - usual))
        return 100 / (1 + exp(-(Rules.slope * Baseline.withoutNoise(zScore) + odds)))
    }

    private func compared(
        _ kind: Contributor.Kind, _ signal: NightSignal, shown: Double?, unit: (Double) -> Double = { $0 },
        score: (Double, Baseline) -> Double
    ) -> Contributor {
        let past = signal.history(before: day, in: history.usualNights)
        let baseline = Baseline(past, minimumSpread: signal.minimumSpread)
        let usual = baseline.map { unit($0.center) }
        guard let night, let shown else { return result(kind, usual: usual, missing: .notMeasured) }
        guard let value = signal.value(of: night) else {
            return result(kind, value: shown, usual: usual, missing: .nightNotValid)
        }
        guard let baseline else {
            return result(
                kind, value: shown, missing: .tooLittleHistory(have: past.count, need: Baseline.minimumCount))
        }
        return result(kind, value: shown, usual: usual, score: score(value, baseline))
    }

    private var sleepBalance: Contributor {
        guard let debt = SleepDebt(on: day, nights: history.nights, naps: history.naps, need: history.sleepNeed)
        else {
            let known = SleepDebt.knownNights(on: day, in: history.nights).count
            return result(
                .sleepBalance, missing: .tooLittleHistory(have: known, need: SleepDebt.minimumNights))
        }
        let excess = max(0, debt.minutes - Rules.freeDebt)
        return result(
            .sleepBalance, value: debt.minutes, score: 100 - 100 * excess / (Rules.worstDebt - Rules.freeDebt))
    }

    private var previousLoad: Contributor {
        let yesterday = day - 1
        let form = TrainingForm(before: yesterday, loads: history.loads)
        guard let load = history.loads.first(where: { $0.day == yesterday }), load.isWorn else {
            return result(.previousLoad, usual: form?.fitness, missing: .notMeasured)
        }
        guard let form else {
            let worn = TrainingForm.wornDays(before: yesterday, loads: history.loads).count
            return result(
                .previousLoad, value: load.total,
                missing: .tooLittleHistory(have: worn, need: TrainingForm.minimumDays))
        }
        // Compared without dividing by a usual load of 0.
        let ratio = load.total <= Rules.freeLoadRatio * form.fitness ? 0 : load.total / form.fitness
        let score = 100 - Rules.pointsPerLoadRatio * max(0, ratio - Rules.freeLoadRatio)
        return result(
            .previousLoad, value: load.total, usual: form.fitness, score: max(Rules.lowestLoadScore, score))
    }

    private var lowestHeartRateTiming: Contributor {
        guard let night, let lowest = night.lowestHeartRateTime else {
            return result(.lowestHeartRateTiming, missing: .notMeasured)
        }
        let percent = 100 * Double(lowest - night.sleepStart) / Double(night.sleepEnd - night.sleepStart)
        let score = 100 - Rules.pointsPerNightPercent * max(0, percent - 50)
        return result(.lowestHeartRateTiming, value: percent, score: max(Rules.lowestTimingScore, score))
    }

    /// Scores are whole numbers from here on, so the result can be worked out by hand from what is shown.
    private func result(
        _ kind: Contributor.Kind, value: Double? = nil, usual: Double? = nil, score: Double? = nil,
        missing: Contributor.Missing? = nil
    ) -> Contributor {
        Contributor(
            kind: kind, value: value, usual: usual, score: score.map { Int(min(100, max(0, $0)).rounded()) },
            missing: score == nil ? missing ?? .notMeasured : nil, impact: nil)
    }
}
