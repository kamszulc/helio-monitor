import Foundation

/// The one maximum heart rate for zones and load (unstrap `calculations.md` §4).
public struct MaximumHeartRate: Equatable, Sendable {
    public enum Rules {
        public static let tested = 120...230
        static let age = 1...120
        static let strap = 140...225
        /// How far measured peaks can raise an estimate.
        static let maximumRaise = 15
        static let peakDays = 90
        /// Two days confirm each other when their peaks are this close.
        static let peakAgreement = 3.0
        /// A minute is a peak only with a neighbouring minute this close. A lone spike is not a heartbeat.
        static let neighbourAgreement = 10.0
    }

    public enum Source: Sendable {
        /// Typed in by the user.
        case tested
        /// 208 - 0.7 x age (Tanaka).
        case age
        /// What the strap assumes for the user.
        case strap
    }

    /// Whole beats per minute, so zone limits on the screen are the ones used for counting.
    public let value: Int
    public let source: Source
    /// Measured peaks were higher than the estimate.
    public let isRaised: Bool

    /// Values out of range are ignored. Nil when none is left: there is no guess for an unknown user.
    /// - Parameters:
    ///   - strapValue: `WorkoutEffect.userMaximumHeartRate`, not the peak of a workout.
    ///   - observedPeak: From `observedPeak(on:dayPeaks:)`. Never changes a tested value.
    public init?(tested: Int? = nil, age: Int? = nil, strapValue: Int? = nil, observedPeak: Double? = nil) {
        if let tested, Rules.tested.contains(tested) {
            value = tested
            source = .tested
            isRaised = false
            return
        }
        let estimate: Int
        if let age, Rules.age.contains(age) {
            estimate = Int((208 - 0.7 * Double(age)).rounded())
            source = .age
        } else if let strapValue, Rules.strap.contains(strapValue) {
            estimate = strapValue
            source = .strap
        } else {
            return nil
        }
        let peak = observedPeak.map { Int($0.rounded()) } ?? estimate
        value = min(max(estimate, peak), estimate + Rules.maximumRaise)
        isRaised = value > estimate
    }

    /// The highest minute of a day that a neighbouring minute confirms.
    /// - Parameter strapMaximum: The strap's own maximum of that day; can raise the peak only when close to it.
    public static func dayPeak(heartRate: [Sample], strapMaximum: Int? = nil) -> Double? {
        let minutes = Statistics.minuteAverages(heartRate.filter(\.isHeartRate))
        let confirmed = minutes.filter { minute, value in
            [minute - 1, minute + 1].contains { neighbour in
                minutes[neighbour].map { abs($0 - value) <= Rules.neighbourAgreement } ?? false
            }
        }
        guard let peak = confirmed.values.max() else { return nil }
        guard let strapMaximum = strapMaximum.map({ Sample(time: 0, value: Double($0)) }), strapMaximum.isHeartRate,
            abs(strapMaximum.value - peak) <= Rules.neighbourAgreement
        else { return peak }
        return max(peak, strapMaximum.value)
    }

    /// The highest peak that two of the 90 days up to and including `day` agree on: the lower of the two.
    public static func observedPeak(on day: DayNumber, dayPeaks: [DayNumber: Double]) -> Double? {
        let peaks = dayPeaks.filter { $0.key <= day && $0.key > day - Rules.peakDays }.values.sorted(by: >)
        return zip(peaks, peaks.dropFirst()).first { $0 - $1 <= Rules.peakAgreement }?.1
    }
}

/// Resting heart rate while awake, which the heart-rate reserve is defined against (§4).
public enum DaytimeRestingHeartRate {
    static let days = 14
    /// How far back the usual difference between day and night is looked for.
    static let gapDays = 60
    static let typicalGap = 3.0

    /// Looks at the 14 days up to and including `day`. Nil without any resting heart rate there.
    /// - Parameter daily: The strap's resting heart rate of each day.
    public static func value(on day: DayNumber, daily: [DayNumber: Double], nights: [Night]) -> Double? {
        let daily = daily.filter { $0.key <= day && Sample(time: 0, value: $0.value).isHeartRate }
        let recent = daily.filter { $0.key > day - days }.map(\.value)
        if let median = Statistics.median(recent) { return median }

        let nightly = nights.filter { $0.day <= day && $0.day > day - gapDays }.compactMap { night in
            NightSignal.restingHeartRate.value(of: night).map { (day: night.day, value: $0) }
        }
        guard let median = Statistics.median(nightly.filter { $0.day > day - days }.map(\.value)) else { return nil }
        let gaps = nightly.compactMap { night in daily[night.day].map { $0 - night.value } }
        return median + (Statistics.median(gaps) ?? typicalGap)
    }
}

/// Chooses the TRIMP curve.
public enum Sex: String, Codable, Sendable {
    case female
    case male
}

/// How hard the heart works between resting (0) and maximum (1), and the training impulse that gives (§2).
public struct HeartRateReserve: Equatable, Codable, Sendable {
    public let resting: Double
    public let maximum: Int
    public let sex: Sex?

    /// Nil when the maximum is not above resting. Without `sex` the men's curve is used.
    public init?(resting: Double, maximum: MaximumHeartRate, sex: Sex?) {
        guard resting < Double(maximum.value) else { return nil }
        self.resting = resting
        self.maximum = maximum.value
        self.sex = sex
    }

    /// Between 0 and 1.2.
    public func share(at heartRate: Double) -> Double {
        min(max((heartRate - resting) / (Double(maximum) - resting), 0), 1.2)
    }

    /// Banister's training impulse of one minute.
    public func trimpPerMinute(at heartRate: Double) -> Double {
        let share = share(at: heartRate)
        return switch sex {
        case .female: share * 0.86 * exp(1.67 * share)
        case .male, nil: share * 0.64 * exp(1.92 * share)
        }
    }
}
