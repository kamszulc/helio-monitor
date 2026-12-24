// What the strap's history says about health, cleaned up. Ported from unstrap's `Records.kt` (MIT).
//
// Times are UTC epoch seconds. A value the strap did not measure, or an impossible one, is nil; a record with
// nothing left in it is not in the list at all. Fields named `raw…` have a meaning nobody has confirmed yet.

/// The records of one chunk.
public enum HealthRecords: Equatable, Sendable {
    /// Type 1.
    case activity([ActivityMinute])
    /// Type 88.
    case activityExtended([ActivityDetailMinute])
    /// Type 72. One record per day, sorted by day.
    case sleep([SleepRecord])
    /// Types 76 and 87. One sample per second at most, sorted by time.
    case heartRate([SecondHeartRate])
    /// Type 73.
    case hrvRMSSD([HRVSample])
    /// Type 78.
    case hrvSDNN([HRVSample])
    /// Type 58.
    case restingHeartRate([DailyHeartRate])
    /// Type 86.
    case restingHeartRateRealtime([RealtimeRestingHeartRate])
    /// Type 61.
    case dailyMaxHeartRate([DailyHeartRate])
    /// Type 37.
    case spo2([SpO2Reading])
    /// Type 38.
    case sleepSpO2([SleepSpO2Sample])
    /// Types 18 and 19.
    case stress([StressSample])
    /// Type 46.
    case skinTemperature([SkinTemperatureMinute])
    /// Type 56.
    case breathRate([BreathRateSample])
    /// Type 13.
    case pai([PAIRecord])
    /// Nothing could be read; the bytes are kept as they came.
    case unreadable(UnreadableHistory)

    /// Number of records, 0 when unreadable.
    public var count: Int {
        switch self {
        case .activity(let records): records.count
        case .activityExtended(let records): records.count
        case .sleep(let records): records.count
        case .heartRate(let records): records.count
        case .hrvRMSSD(let records), .hrvSDNN(let records): records.count
        case .restingHeartRate(let records), .dailyMaxHeartRate(let records): records.count
        case .restingHeartRateRealtime(let records): records.count
        case .spo2(let records): records.count
        case .sleepSpO2(let records): records.count
        case .stress(let records): records.count
        case .skinTemperature(let records): records.count
        case .breathRate(let records): records.count
        case .pai(let records): records.count
        case .unreadable: 0
        }
    }
}

public struct UnreadableHistory: Error, Equatable, Sendable {
    public enum Reason: Error, Equatable, Sendable {
        /// `HealthParser` does not know this type.
        case unsupportedType
        case unsupportedVersion(Int)
        /// The bytes do not look like any known layout of this type.
        case unknownLayout
        /// The bytes do not divide into whole records.
        case wrongLength
        /// No record has a believable time.
        case implausibleTime
    }

    public let reason: Reason
    /// With the payload exactly as the strap sent it (after decompression).
    public let chunk: HistoryChunk

    public init(reason: Reason, chunk: HistoryChunk) {
        self.reason = reason
        self.chunk = chunk
    }
}

/// One minute of type 1.
public struct ActivityMinute: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
        case still = 0
        case walking, running, notWorn, remSleep, nonREMSleep, charging, onBed, dream, userSleep
    }

    public let time: Int
    /// Low four bits: `kind`. High four bits: a state of the firmware.
    public let rawMode: UInt8
    public let intensity: Int?
    public let steps: Int?
    public let heartRate: Int?
    /// Bytes 4 to 7 of an 8-byte record; empty in 4-byte ones.
    public let rawSleep: [UInt8]

    public init(time: Int, rawMode: UInt8, intensity: Int?, steps: Int?, heartRate: Int?, rawSleep: [UInt8]) {
        self.time = time
        self.rawMode = rawMode
        self.intensity = intensity
        self.steps = steps
        self.heartRate = heartRate
        self.rawSleep = rawSleep
    }

    /// Nil for a code that is not known.
    public var kind: Kind? { Kind(rawValue: rawMode & 0x0F) }
    /// Nil when `kind` is not known.
    public var isWorn: Bool? { kind.map { $0 != .notWorn && $0 != .charging } }
}

/// One minute of type 88. The unit of the durations is not confirmed, probably seconds.
public struct ActivityDetailMinute: Equatable, Sendable {
    public let time: Int
    public let version: Int
    public let rawDistanceType: Int
    public let floors: Int?
    public let runDuration: Int?
    public let fatBurnDuration: Int?
    public let standDuration: Int?
    public let walkDuration: Int?
    public let sitDuration: Int?
    public let steps: Int?
    public let calories: Int?
    public let distanceCentimetres: Int?

    public init(
        time: Int, version: Int, rawDistanceType: Int, floors: Int?, runDuration: Int?, fatBurnDuration: Int?,
        standDuration: Int?, walkDuration: Int?, sitDuration: Int?, steps: Int?, calories: Int?,
        distanceCentimetres: Int?
    ) {
        self.time = time
        self.version = version
        self.rawDistanceType = rawDistanceType
        self.floors = floors
        self.runDuration = runDuration
        self.fatBurnDuration = fatBurnDuration
        self.standDuration = standDuration
        self.walkDuration = walkDuration
        self.sitDuration = sitDuration
        self.steps = steps
        self.calories = calories
        self.distanceCentimetres = distanceCentimetres
    }
}

public struct SecondHeartRate: Equatable, Sendable {
    public let time: Int
    public let heartRate: Int

    public init(time: Int, heartRate: Int) {
        self.time = time
        self.heartRate = heartRate
    }
}

public struct HRVSample: Equatable, Sendable {
    public let time: Int
    /// Seconds from UTC, as the strap recorded it.
    public let utcOffset: Int?
    public let milliseconds: Double

    public init(time: Int, utcOffset: Int?, milliseconds: Double) {
        self.time = time
        self.utcOffset = utcOffset
        self.milliseconds = milliseconds
    }
}

/// The strap's own resting or maximum heart rate of a day.
public struct DailyHeartRate: Equatable, Sendable {
    public let time: Int
    public let utcOffset: Int?
    public let heartRate: Int

    public init(time: Int, utcOffset: Int?, heartRate: Int) {
        self.time = time
        self.utcOffset = utcOffset
        self.heartRate = heartRate
    }
}

public struct RealtimeRestingHeartRate: Equatable, Sendable {
    public let time: Int
    public let utcOffset: Int?
    public let heartRate: Int?
    public let baseline: Int?
    public let rawLevel: Int

    public init(time: Int, utcOffset: Int?, heartRate: Int?, baseline: Int?, rawLevel: Int) {
        self.time = time
        self.utcOffset = utcOffset
        self.heartRate = heartRate
        self.baseline = baseline
        self.rawLevel = rawLevel
    }
}

public struct SpO2Reading: Equatable, Sendable {
    public let time: Int
    public let percent: Int
    /// Measured by the strap on its own, not on demand.
    public let isAutomatic: Bool
    /// The 60 samples before this reading, nil where there is none; empty in old layouts. Their spacing is
    /// not known.
    public let precedingSamples: [Int?]

    public init(time: Int, percent: Int, isAutomatic: Bool, precedingSamples: [Int?]) {
        self.time = time
        self.percent = percent
        self.isAutomatic = isAutomatic
        self.precedingSamples = precedingSamples
    }
}

public struct SleepSpO2Sample: Equatable, Sendable {
    public let time: Int
    public let percent: Int
    /// Probably the seconds the measurement took.
    public let rawDuration: Int
    /// high[6], low[6], signal quality[8], extend[4]; empty in old layouts.
    public let rawDetails: [UInt8]

    public init(time: Int, percent: Int, rawDuration: Int, rawDetails: [UInt8]) {
        self.time = time
        self.percent = percent
        self.rawDuration = rawDuration
        self.rawDetails = rawDetails
    }
}

public struct StressSample: Equatable, Sendable {
    public let time: Int
    /// 1 to 100.
    public let stress: Int
    /// One of the per-minute values (type 19), not a single measurement (type 18).
    public let isAllDay: Bool

    public init(time: Int, stress: Int, isAllDay: Bool) {
        self.time = time
        self.stress = stress
        self.isAllDay = isAllDay
    }
}

public struct SkinTemperatureMinute: Equatable, Sendable {
    public let time: Int
    /// Only 20 to 42 °C: off the wrist the sensor shows the temperature of the room.
    public let skinCelsius: Double?
    public let ambientCelsius: Double?

    public init(time: Int, skinCelsius: Double?, ambientCelsius: Double?) {
        self.time = time
        self.skinCelsius = skinCelsius
        self.ambientCelsius = ambientCelsius
    }
}

public struct BreathRateSample: Equatable, Sendable {
    public let time: Int
    public let utcOffset: Int?
    public let breathsPerMinute: Int
    public let rawSignalToNoise: Int
    public let rawChannel: Int

    public init(time: Int, utcOffset: Int?, breathsPerMinute: Int, rawSignalToNoise: Int, rawChannel: Int) {
        self.time = time
        self.utcOffset = utcOffset
        self.breathsPerMinute = breathsPerMinute
        self.rawSignalToNoise = rawSignalToNoise
        self.rawChannel = rawChannel
    }
}

public struct PAIRecord: Equatable, Sendable {
    public struct Zone: Equatable, Sendable {
        public let pai: Double?
        public let minutes: Int?
        /// Heart rate limit, version 5 and later.
        public let limit: Int?

        public init(pai: Double?, minutes: Int?, limit: Int?) {
            self.pai = pai
            self.minutes = minutes
            self.limit = limit
        }
    }

    public let time: Int
    public let version: Int
    public let utcOffset: Int?
    /// Seven values.
    public let activityScores: [Double?]
    /// Seven values, or empty in version 1.
    public let nextActivityScores: [Double?]
    public let low: Zone
    public let medium: Zone
    public let high: Zone
    public let daily: Double?
    public let total: Double?
    public let restingHeartRate: Int?
    public let maxHeartRate: Int?
    public let rawIndex: Int
    public let rawType: Int
    public let rawGender: Int?
    public let age: Int?

    public init(
        time: Int, version: Int, utcOffset: Int?, activityScores: [Double?], nextActivityScores: [Double?], low: Zone,
        medium: Zone, high: Zone, daily: Double?, total: Double?, restingHeartRate: Int?, maxHeartRate: Int?,
        rawIndex: Int, rawType: Int, rawGender: Int?, age: Int?
    ) {
        self.time = time
        self.version = version
        self.utcOffset = utcOffset
        self.activityScores = activityScores
        self.nextActivityScores = nextActivityScores
        self.low = low
        self.medium = medium
        self.high = high
        self.daily = daily
        self.total = total
        self.restingHeartRate = restingHeartRate
        self.maxHeartRate = maxHeartRate
        self.rawIndex = rawIndex
        self.rawType = rawType
        self.rawGender = rawGender
        self.age = age
    }
}
