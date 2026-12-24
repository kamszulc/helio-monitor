/// A nightly value that is compared with the user's own history.
public enum NightSignal: CaseIterable, Sendable {
    /// ln(RMSSD).
    case hrv
    case restingHeartRate
    case sleepHeartRate
    case breathingRate
    case skinTemperature
    case bloodOxygen

    /// The spread never goes below this, so a very steady history cannot make a tiny change look big.
    public var minimumSpread: Double {
        switch self {
        case .hrv: 0.05
        case .restingHeartRate, .sleepHeartRate: 2
        case .breathingRate: 0.5
        case .skinTemperature: 0.15
        case .bloodOxygen: 0.5
        }
    }

    /// Nil when the night has no value, or none that may be compared: HRV and heart rate need a valid night.
    public func value(of night: Night) -> Double? {
        switch self {
        case .hrv: night.isValid ? night.lnRMSSD : nil
        case .restingHeartRate: night.isValid ? night.restingHeartRate : nil
        case .sleepHeartRate: night.isValid ? night.sleepHeartRate : nil
        case .breathingRate: night.breathingRate
        case .skinTemperature: night.skinTemperature
        case .bloodOxygen: night.bloodOxygen
        }
    }

    /// The values a baseline for `day` is made of: from the nights before it, at most `Baseline.nights` back.
    /// `nights` holds one night per day, in any order; leave out those that should not shape the baseline.
    public func history(before day: DayNumber, in nights: [Night]) -> [Double] {
        nights.filter { $0.day < day && $0.day >= day - Baseline.nights }.compactMap(value(of:))
    }
}

/// What is usual for the user: median and MAD (unstrap `calculations.md` §2).
public struct Baseline: Equatable, Sendable {
    public static let minimumCount = 7
    public static let nights = 60
    /// Makes the MAD of normally distributed values equal to their standard deviation.
    static let madScale = 1.4826

    public let center: Double
    public let spread: Double
    /// How many values it is made of.
    public let count: Int

    /// Nil with fewer than `minimumCount` values.
    public init?(_ values: [Double], minimumSpread: Double) {
        guard values.count >= Self.minimumCount, let center = Statistics.median(values),
            let deviation = Statistics.median(values.map { abs($0 - center) })
        else { return nil }
        self.center = center
        spread = max(Self.madScale * deviation, minimumSpread)
        count = values.count
    }

    /// The baseline that the night of `day` is compared with; that night is not part of it.
    public init?(of signal: NightSignal, before day: DayNumber, in nights: [Night]) {
        self.init(signal.history(before: day, in: nights), minimumSpread: signal.minimumSpread)
    }

    /// Changes smaller than this many spreads are noise.
    static let deadZone = 0.5

    /// Takes the dead zone off a z-score, so 0.4 becomes 0 and -1.2 becomes -0.7.
    static func withoutNoise(_ zScore: Double) -> Double {
        zScore.sign == .minus ? min(0, zScore + deadZone) : max(0, zScore - deadZone)
    }

    /// How many spreads above (positive) or below (negative) the usual value.
    public func zScore(_ value: Double) -> Double {
        (value - center) / spread
    }
}
