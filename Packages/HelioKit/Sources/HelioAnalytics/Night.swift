import Foundation

/// One night in numbers (unstrap `calculations.md` §3). Nil means there was not enough data.
public struct Night: Equatable, Codable, Sendable {
    public enum Rules {
        /// Milliseconds; samples outside are errors of the sensor.
        public static let rmssd = 5.0...200.0
        static let restingWindowMinutes = 30
        static let restingWindowMinimumMinutes = 20
        static let lowestWindowMinutes = 10
        static let lowestWindowMinimumMinutes = 7
        static let minimumSkinTemperatures = 30
        static let minimumBloodOxygens = 5
        static let strapSleepScore = 1...100
        /// What a valid night needs.
        public static let minimumMinutesAsleep = 180
        public static let minimumRMSSDSamples = 6
        public static let minimumHeartRateMinutes = 120
    }

    /// Why a night does not count as valid.
    public enum Shortfall: String, CaseIterable, Codable, Sendable {
        case sleep
        case rmssd
        case heartRate
    }

    /// The day the sleep ended on.
    public let day: DayNumber
    /// UTC epoch seconds, `end` is exclusive.
    public let sleepStart: Int
    public let sleepEnd: Int
    public let minutesAsleep: Int?
    /// The strap's own rating of the sleep, 1-100.
    public let strapSleepScore: Int?
    /// Minutes awake between first falling asleep and the last waking up.
    public let minutesAwakeAfterOnset: Int?
    /// Mean RMSSD in milliseconds.
    public let rmssd: Double?
    /// The lowest 30-minute average.
    public let restingHeartRate: Double?
    /// The average of the whole sleep.
    public let sleepHeartRate: Double?
    /// The middle of the lowest 10-minute average, UTC epoch seconds.
    public let lowestHeartRateTime: Int?
    public let skinTemperature: Double?
    public let breathingRate: Double?
    public let bloodOxygen: Double?
    /// Empty for a valid night. HRV and heart rate of any other night may be shown, but never scored.
    public let shortfalls: Set<Shortfall>

    public var isValid: Bool { shortfalls.isEmpty }
    /// HRV on the scale used for comparing nights.
    public var lnRMSSD: Double? { rmssd.map { log($0) } }

    public init(_ input: NightInput) {
        let sleep = input.sleep
        func inSleep(_ samples: [Sample]) -> [Sample] {
            samples.filter { $0.time >= sleep.start && $0.time < sleep.end }
        }
        func mean(_ samples: [Sample], atLeast minimum: Int = 1) -> Double? {
            let values = inSleep(samples).map(\.value)
            return values.count >= minimum ? Statistics.mean(values) : nil
        }

        day = input.day
        sleepStart = sleep.start
        sleepEnd = sleep.end
        minutesAsleep = sleep.minutesAsleep
        strapSleepScore = sleep.score.flatMap { Rules.strapSleepScore.contains($0) ? $0 : nil }
        minutesAwakeAfterOnset = sleep.minutesAwakeAfterOnset

        let variability = inSleep(input.rmssd).filter { Rules.rmssd.contains($0.value) }
        rmssd = Statistics.mean(variability.map(\.value))

        let heart = MinuteAverages(
            inSleep(input.heartRate).filter { $0.isHeartRate }, during: sleep)
        restingHeartRate =
            heart.lowestWindow(minutes: Rules.restingWindowMinutes, atLeast: Rules.restingWindowMinimumMinutes)?
            .average
        lowestHeartRateTime =
            heart.lowestWindow(minutes: Rules.lowestWindowMinutes, atLeast: Rules.lowestWindowMinimumMinutes)?
            .middle
        sleepHeartRate = Statistics.mean(Array(heart.values.values))

        skinTemperature = mean(input.skinTemperature, atLeast: Rules.minimumSkinTemperatures)
        breathingRate = mean(input.breathingRate)
        bloodOxygen = mean(input.bloodOxygen, atLeast: Rules.minimumBloodOxygens)

        var shortfalls: Set<Shortfall> = []
        if (minutesAsleep ?? 0) < Rules.minimumMinutesAsleep { shortfalls.insert(.sleep) }
        if variability.count < Rules.minimumRMSSDSamples { shortfalls.insert(.rmssd) }
        if heart.values.count < Rules.minimumHeartRateMinutes { shortfalls.insert(.heartRate) }
        self.shortfalls = shortfalls
    }
}

extension SleepSession {
    private var length: Int { (end - start) / 60 }

    /// The strap's stage totals; without believable ones, the length of the sleep less the time awake.
    var minutesAsleep: Int? {
        if let lightMinutes, let deepMinutes, let remMinutes {
            let total = lightMinutes + deepMinutes + remMinutes
            if total > 0, total <= length { return total }
        }
        let awake = awakeMinutes ?? (stages.isEmpty ? nil : Self.minutes(stages.filter(\.isAwake)))
        return awake.flatMap { $0 < length ? length - $0 : nil }
    }

    var minutesAwakeAfterOnset: Int? {
        let asleep = stages.filter { !$0.isAwake }
        guard let onset = asleep.map(\.start).min(), let wake = asleep.map(\.end).max() else { return nil }
        return Self.minutes(stages.filter { $0.isAwake && $0.start >= onset && $0.end <= wake })
    }

    private static func minutes(_ stages: [Stage]) -> Int {
        stages.reduce(0) { $0 + $1.end - $1.start } / 60
    }
}

/// Averages per clock minute, keyed by minutes since 1970.
private struct MinuteAverages {
    let values: [Int: Double]

    private let first: Int
    private let last: Int

    /// `samples` lie within `sleep`.
    init(_ samples: [Sample], during sleep: SleepSession) {
        first = sleep.start / 60
        last = (sleep.end - 1) / 60
        values = Statistics.minuteAverages(samples)
    }

    /// The earliest of equally low ones. Windows lie entirely within the sleep.
    func lowestWindow(minutes: Int, atLeast minimum: Int) -> (average: Double, middle: Int)? {
        guard last - first + 1 >= minutes else { return nil }
        var lowest: (average: Double, middle: Int)?
        for start in first...(last - minutes + 1) {
            let present = (start..<start + minutes).compactMap { values[$0] }
            guard present.count >= minimum, let average = Statistics.mean(present) else { continue }
            if lowest.map({ average < $0.average }) ?? true {
                lowest = (average, start * 60 + minutes * 30)
            }
        }
        return lowest
    }
}
