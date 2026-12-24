/// One measurement. `time` is UTC epoch seconds. A value that was not measured is not in the list at all.
public struct Sample: Equatable, Sendable {
    public let time: Int
    public let value: Double

    public init(time: Int, value: Double) {
        self.time = time
        self.value = value
    }
}

/// The main sleep of a night as the strap describes it. Times are UTC epoch seconds, `end` is exclusive.
public struct SleepSession: Equatable, Sendable {
    public struct Stage: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let isAwake: Bool

        public init(start: Int, end: Int, isAwake: Bool) {
            self.start = start
            self.end = end
            self.isAwake = isAwake
        }
    }

    public let start: Int
    public let end: Int
    public let stages: [Stage]
    public let lightMinutes: Int?
    public let deepMinutes: Int?
    /// Nil also when the strap does not tell REM apart.
    public let remMinutes: Int?
    public let awakeMinutes: Int?
    /// The strap's own rating of the sleep, 1-100.
    public let score: Int?

    public init(
        start: Int, end: Int, stages: [Stage] = [], lightMinutes: Int? = nil, deepMinutes: Int? = nil,
        remMinutes: Int? = nil, awakeMinutes: Int? = nil, score: Int? = nil
    ) {
        self.start = start
        self.end = end
        self.stages = stages
        self.lightMinutes = lightMinutes
        self.deepMinutes = deepMinutes
        self.remMinutes = remMinutes
        self.awakeMinutes = awakeMinutes
        self.score = score
    }
}

/// What was measured around one night. Lists may reach beyond the sleep and need no order.
public struct NightInput: Equatable, Sendable {
    /// The day the sleep ended on.
    public let day: DayNumber
    public let sleep: SleepSession
    /// Beats per minute, at any spacing: samples of the same minute are averaged first.
    public let heartRate: [Sample]
    /// Milliseconds.
    public let rmssd: [Sample]
    /// Degrees Celsius.
    public let skinTemperature: [Sample]
    /// Breaths per minute.
    public let breathingRate: [Sample]
    /// Percent, from the automatic measurements during sleep.
    public let bloodOxygen: [Sample]

    public init(
        day: DayNumber, sleep: SleepSession, heartRate: [Sample] = [], rmssd: [Sample] = [],
        skinTemperature: [Sample] = [], breathingRate: [Sample] = [], bloodOxygen: [Sample] = []
    ) {
        self.day = day
        self.sleep = sleep
        self.heartRate = heartRate
        self.rmssd = rmssd
        self.skinTemperature = skinTemperature
        self.breathingRate = breathingRate
        self.bloodOxygen = bloodOxygen
    }
}
