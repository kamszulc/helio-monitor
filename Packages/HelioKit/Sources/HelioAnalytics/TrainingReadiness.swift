import HelioLanguage

/// Whether today is a day for a hard training, 0-100. Recovery tells how the body took the night; this takes off what
/// the training of the last days still costs. Our own rules: unstrap has no such result.
///
/// The score is `recovery` less the points of `load` and `lastHardTraining`, never below 0.
public struct TrainingReadiness: Equatable, Codable, Sendable {
    public enum Rules {
        /// Fatigue up to this many times the fitness costs nothing: weeks are never quite the same.
        static let freeRatio = 1.1
        static let pointsPerRatio = 50.0
        public static let mostLoadPoints = 30
        /// A small usual load would turn every walk into a heavy week.
        static let smallestFitness = 20.0
        /// TRIMP of a hard training, about an hour at 55% of the heart-rate reserve.
        public static let hardTraining = 60.0
        /// Hours until a hard training costs nothing: 24 for the smallest one, 48 for twice as much or more.
        static let recoveryHours = 24.0...48.0
        public static let mostTrainingPoints = 30
        /// Trainings of the day itself and of this many days before it.
        static let trainingDays = 3
    }

    public enum Withheld: Equatable, Codable, Sendable {
        case noRecovery(Recovery.Withheld)
        /// Without it there is no training load.
        case noMaximumHeartRate
        /// Worn days, for the usual load.
        case tooFewDays(have: Int, need: Int)
    }

    public struct Load: Equatable, Codable, Sendable {
        /// The 7-day average of the daily load, with what today has added to it.
        public let fatigue: Double
        /// The 42-day average.
        public let fitness: Double
        /// 0 to `Rules.mostLoadPoints`.
        public let points: Int

        init(fatigue: Double, fitness: Double) {
            self.fatigue = fatigue
            self.fitness = fitness
            let ratio = fatigue / max(fitness, Rules.smallestFitness)
            let points = (ratio - Rules.freeRatio) * Rules.pointsPerRatio
            self.points = Int(min(Double(Rules.mostLoadPoints), max(0, points)).rounded())
        }
    }

    public struct HardTraining: Equatable, Codable, Sendable {
        /// UTC epoch seconds.
        public let end: Int
        /// TRIMP.
        public let load: Double
        public let hoursSince: Double
        public let hoursNeeded: Double
        /// 0 to `Rules.mostTrainingPoints`.
        public let points: Int

        /// Nil for a training that was not hard, or not over yet.
        init?(_ training: MeasuredTraining, at time: Int) {
            let load = training.load.total
            guard load >= Rules.hardTraining, training.end <= time else { return nil }
            end = training.end
            self.load = load
            hoursSince = Double(time - training.end) / 3600
            hoursNeeded = min(
                Rules.recoveryHours.upperBound, Rules.recoveryHours.lowerBound * load / Rules.hardTraining)
            let left = max(0, 1 - hoursSince / hoursNeeded)
            points = Int((Double(Rules.mostTrainingPoints) * left).rounded())
        }
    }

    public enum Advice: String, Codable, Sendable {
        case hard, moderate, easy, rest
    }

    public enum Reason: String, Codable, Sendable {
        case unusualSignals, recovery, load, lastHardTraining
    }

    public let day: DayNumber
    /// The moment it is worked out for: the last measurement of the day. UTC epoch seconds.
    public let time: Int?
    public let score: Int?
    public let withheld: Withheld?
    /// The recovery score without the part for yesterday's load, which counts here.
    public let recovery: Int?
    /// `learning` when recovery is still learning what is usual.
    public let phase: Recovery.Phase
    public let load: Load?
    /// The hard training of the last days that costs most. Nil: there was none.
    public let lastHardTraining: HardTraining?
    /// False: the strap was off, so a training may be missing here.
    public let isYesterdayMeasured: Bool
    public let advice: Advice?
    /// What took most away. Nil when a hard training is fine, and without a score.
    public let reason: Reason?

    /// - Parameters:
    ///   - loads: One per day, in any order.
    ///   - time: Of the last measurement on the day of `recovery`; nil when there is none.
    ///   - hasMaximumHeartRate: Whether it is known.
    public init(_ recovery: Recovery, loads: [DailyLoad], at time: Int?, hasMaximumHeartRate: Bool = true) {
        let day = recovery.day
        self.day = day
        self.time = time
        phase = recovery.phase
        self.recovery = recovery.scoreWithoutLoad
        isYesterdayMeasured = loads.contains { $0.day == day - 1 && $0.isWorn }
        let form = TrainingForm(before: day, loads: loads)
        let today = loads.first { $0.day == day }?.total
        load = form.map { Load(fatigue: $0.fatigue(after: today), fitness: $0.fitness) }
        let trainings = loads.filter { $0.day <= day && $0.day >= day - Rules.trainingDays }.flatMap(\.trainings)
        // Among those that cost the same, for example nothing, the latest.
        lastHardTraining = time.flatMap { time in
            MeasuredTraining.merged(trainings).compactMap { HardTraining($0, at: time) }
                .max { ($0.points, $0.end) < ($1.points, $1.end) }
        }

        if let reason = recovery.withheld {
            withheld = .noRecovery(reason)
        } else if load == nil {
            let worn = TrainingForm.wornDays(before: day, loads: loads).count
            withheld =
                worn == 0 && !hasMaximumHeartRate
                ? .noMaximumHeartRate : .tooFewDays(have: worn, need: TrainingForm.minimumDays)
        } else {
            withheld = nil
        }
        guard withheld == nil, let rested = self.recovery, let load else {
            (score, advice, reason) = (nil, nil, nil)
            return
        }
        let trainingPoints = lastHardTraining?.points ?? 0
        let score = max(0, rested - load.points - trainingPoints)
        self.score = score
        guard recovery.signals != .alert else {
            (advice, reason) = (.rest, .unusualSignals)
            return
        }
        // The same limits as the words for recovery.
        let advice: Advice = score >= 70 ? .hard : score >= 50 ? .moderate : score >= 30 ? .easy : .rest
        self.advice = advice
        let costs: [(reason: Reason, points: Int)] = [
            (.recovery, Recovery.usualScore - rested), (.load, load.points), (.lastHardTraining, trainingPoints),
        ]
        reason = advice == .hard ? nil : costs.max { $0.points < $1.points }?.reason
    }
}

extension TrainingReadiness {
    /// One sentence with the advice, or why there is none.
    public var sentence: String {
        if let withheld { return withheld.sentence }
        let advice =
            switch advice {
            case .hard: localized(.Analytics.readinessAdviceHard)
            case .moderate: localized(.Analytics.readinessAdviceModerate)
            case .easy: localized(.Analytics.readinessAdviceEasy)
            case .rest, nil: localized(.Analytics.readinessAdviceRest)
            }
        let reason: String? =
            switch reason {
            case .unusualSignals: localized(.Analytics.readinessReasonSignals)
            case .recovery: localized(.Analytics.readinessReasonRecovery)
            case .load: localized(.Analytics.readinessReasonLoad)
            case .lastHardTraining: localized(.Analytics.readinessReasonHardTraining)
            case nil: nil
            }
        guard let reason else { return localized(.Analytics.readinessSentence(advice: advice)) }
        return localized(.Analytics.readinessSentenceBecause(advice: advice, reason: reason))
    }
}

extension TrainingReadiness.Withheld {
    fileprivate var sentence: String {
        switch self {
        case .noRecovery: localized(.Analytics.readinessNoRecovery)
        case .noMaximumHeartRate: localized(.Analytics.readinessNoMaximumHeartRate)
        case .tooFewDays(let have, let need):
            localized(.Analytics.readinessTooFewDays(have: have, need: need))
        }
    }
}
