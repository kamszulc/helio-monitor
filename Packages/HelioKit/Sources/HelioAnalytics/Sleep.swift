/// How much sleep a night should bring (unstrap `calculations.md` §9).
public enum SleepNeed {
    /// What the user may choose in the profile.
    public static let choices = 420...540
    static let adultMinutes = 480
    static let seniorMinutes = 450
    static let seniorAge = 65

    /// In minutes. The user's own choice wins; one out of range is ignored.
    public static func minutes(age: Int?, chosen: Int? = nil) -> Int {
        if let chosen, choices.contains(chosen) { return chosen }
        return (age ?? 0) >= seniorAge ? seniorMinutes : adultMinutes
    }
}

/// Sleep still owed from the last two weeks (unstrap `calculations.md` §9).
public struct SleepDebt: Equatable, Sendable {
    public static let nights = 14
    public static let minimumNights = 7
    /// Old debt halves over 7 nights.
    static let nightlyShare = 0.906
    static let largestRepayment = 120.0

    public let minutes: Double

    /// How things stand on the morning of `day`. Naps of a day (in minutes) count towards the night that ended on
    /// it, except for `day` itself, whose naps are still to come. Nights of unknown length are skipped; nil with
    /// fewer than 7 known ones. `nights` holds one night per day, in any order.
    public init?(on day: DayNumber, nights: [Night], naps: [DayNumber: Int] = [:], need: Int) {
        let known = Self.knownNights(on: day, in: nights).sorted { $0.day < $1.day }
        guard known.count >= Self.minimumNights else { return nil }
        minutes = known.reduce(0) { debt, night in
            let nap = night.day < day ? naps[night.day] ?? 0 : 0
            let shortfall = Double(need - (night.minutesAsleep ?? 0) - nap)
            return max(0, debt * Self.nightlyShare + max(shortfall, -Self.largestRepayment))
        }
    }

    static func knownNights(on day: DayNumber, in nights: [Night]) -> [Night] {
        nights.filter { $0.day <= day && $0.day > day - Self.nights && $0.minutesAsleep != nil }
    }
}

/// How good the last main sleep was, 0-100, with what it is made of (unstrap `calculations.md` §9).
public struct SleepScore: Equatable, Codable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// The strap's own rating. How it is made is not known.
        case strap
        /// `durationWeight` of `duration` and `continuityWeight` of `continuity`.
        case own
    }

    public enum Withheld: String, Codable, Sendable {
        /// No sleep was recorded.
        case noNight
        /// Neither a rating nor the length of the sleep is known.
        case unknownLength
    }

    public static let durationWeight = 0.7
    public static let continuityWeight = 0.3
    private static let freeMinutesAwake = 30.0
    private static let worstMinutesAwake = 120.0

    public let day: DayNumber
    public let value: Int?
    /// Nil without a value.
    public let source: Source?
    public let withheld: Withheld?
    public let minutesAsleep: Int?
    public let minutesNeeded: Int
    /// Between first falling asleep and the last waking up.
    public let minutesAwake: Int?
    /// 0-100, how much of the need was slept; also when the value is the strap's.
    public let duration: Double?
    /// 0-100, how little the sleep was broken. Without it the duration alone is our own score.
    public let continuity: Double?

    /// - Parameter need: From `SleepNeed`.
    public init(on day: DayNumber, night: Night?, need: Int) {
        self.day = day
        minutesNeeded = need
        minutesAsleep = night?.minutesAsleep
        minutesAwake = night?.minutesAwakeAfterOnset
        let duration = night?.minutesAsleep.flatMap { asleep -> Double? in
            guard need > 0 else { return nil }
            let share = Double(asleep) / Double(need)
            return min(100, 100 * share * share)
        }
        let continuity = night?.minutesAwakeAfterOnset.map { awake in
            let excess = Double(awake) - Self.freeMinutesAwake
            return min(100, max(0, 100 - excess * 100 / (Self.worstMinutesAwake - Self.freeMinutesAwake)))
        }
        self.duration = duration
        self.continuity = continuity
        let own = Self.own(duration: duration, continuity: continuity)
        value = night?.strapSleepScore ?? own.map { Int($0.rounded()) }
        source = night?.strapSleepScore != nil ? .strap : own != nil ? .own : nil
        withheld = night == nil ? .noNight : value == nil ? .unknownLength : nil
    }

    /// Not rounded.
    var ownValue: Double? { Self.own(duration: duration, continuity: continuity) }

    private static func own(duration: Double?, continuity: Double?) -> Double? {
        duration.map { duration in
            continuity.map { durationWeight * duration + continuityWeight * $0 } ?? duration
        }
    }
}

extension Night {
    /// 0-100, see `SleepScore`. Our own score is not rounded.
    public func sleepScore(need: Int) -> Double? {
        strapSleepScore.map(Double.init) ?? SleepScore(on: day, night: self, need: need).ownValue
    }
}
