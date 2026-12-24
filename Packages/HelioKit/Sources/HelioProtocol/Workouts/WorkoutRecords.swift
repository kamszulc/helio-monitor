/// Why a piece of workout history cannot be read. It says nothing about the pieces after it.
public enum WorkoutParseError: Error, Equatable, Sendable {
    case truncated
    case malformed
    /// Not the protobuf layout (0x8000), the only one the strap is known to send.
    case unsupportedVersion(Int)
    case noSportType
}

/// History type 5: totals of one workout. A value the strap left out, or an impossible one, is nil.
public struct WorkoutSummary: Equatable, Sendable {
    /// UTC epoch seconds. Identifies the workout: recovery heart rate refers to it.
    public let startTime: Int
    /// Seconds east of UTC, from the phone's time zone the history was requested in.
    public let utcOffset: Int
    /// Zepp's id; `WorkoutSport.name(for:)` names it.
    public let sportType: Int
    public let sportSubtype: Int?
    /// As the strap counts it. In an activity it detected by itself this can be much less than from start to end,
    /// so do not work out the end from it; see `StrapWorkout.endTime`.
    public let totalSeconds: Int?
    /// Without pauses.
    public let exerciseSeconds: Int?
    public let calories: Int?
    public let averageHeartRate: Int?
    public let maximumHeartRate: Int?
    public let minimumHeartRate: Int?
    /// 0 to 5.
    public let aerobicTrainingEffect: Double?
    /// 0 to 5.
    public let anaerobicTrainingEffect: Double?
    /// The strap's own scale, not TRIMP.
    public let trainingLoad: Int?
    public let vo2Max: Int?
    public let steps: Int?

    public init(
        startTime: Int, utcOffset: Int, sportType: Int, sportSubtype: Int?, totalSeconds: Int?, exerciseSeconds: Int?,
        calories: Int?, averageHeartRate: Int?, maximumHeartRate: Int?, minimumHeartRate: Int?,
        aerobicTrainingEffect: Double?, anaerobicTrainingEffect: Double?, trainingLoad: Int?, vo2Max: Int?, steps: Int?
    ) {
        self.startTime = startTime
        self.utcOffset = utcOffset
        self.sportType = sportType
        self.sportSubtype = sportSubtype
        self.totalSeconds = totalSeconds
        self.exerciseSeconds = exerciseSeconds
        self.calories = calories
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.minimumHeartRate = minimumHeartRate
        self.aerobicTrainingEffect = aerobicTrainingEffect
        self.anaerobicTrainingEffect = anaerobicTrainingEffect
        self.trainingLoad = trainingLoad
        self.vo2Max = vo2Max
        self.steps = steps
    }
}

/// History type 6: the course of one workout.
public struct WorkoutDetail: Equatable, Sendable {
    public struct HeartRate: Equatable, Sendable {
        /// UTC epoch milliseconds.
        public let time: Int
        public let bpm: Int

        public init(time: Int, bpm: Int) {
            self.time = time
            self.bpm = bpm
        }
    }

    public struct Event: Equatable, Sendable {
        /// UTC epoch milliseconds.
        public let time: Int
        /// The meaning is unknown; pause and resume are likely among them.
        public let code: Int

        public init(time: Int, code: Int) {
            self.time = time
            self.code = code
        }
    }

    /// The strap keeps recording this many seconds after the end, to measure recovery.
    public static let recoveryTail = 180

    /// About one a second, in order of time, including `recoveryTail`. A missing reading is a gap.
    public let heartRate: [HeartRate]
    public let events: [Event]

    public init(heartRate: [HeartRate], events: [Event]) {
        self.heartRate = heartRate
        self.events = events
    }
}

/// A summary with the detail that belongs to it.
public struct StrapWorkout: Equatable, Sendable {
    public let summary: WorkoutSummary
    /// Nil when the strap has none or it cannot be read.
    public let detail: WorkoutDetail?
    /// Set when the detail could not be fetched: the cursor to ask for type 6 with later.
    public let detailRetryCursor: Int?

    public init(summary: WorkoutSummary, detail: WorkoutDetail?, detailRetryCursor: Int?) {
        self.summary = summary
        self.detail = detail
        self.detailRetryCursor = detailRetryCursor
    }

    /// UTC epoch seconds. `WorkoutEffect.endTime` is better when there is one.
    public var endTime: Int? {
        let recorded = summary.totalSeconds.map { summary.startTime + $0 }
        let measured = detail?.heartRate.last.map { $0.time / 1000 - WorkoutDetail.recoveryTail }
        return [recorded, measured].compactMap(\.self).max()
    }
}

/// History type 59: what the strap worked out after a workout.
public struct WorkoutEffect: Equatable, Sendable {
    /// End of the workout, UTC epoch seconds. There is no reference to its start.
    public let endTime: Int
    /// The maximum the strap assumes for the user, not the highest in this workout.
    public let userMaximumHeartRate: Int?
    /// ml/kg.
    public let epoc: Double?
    public let vo2Max: Double?
    /// 0 to 5.
    public let aerobicTrainingEffect: Double?
    /// 0 to 5.
    public let anaerobicTrainingEffect: Double?
    public let recoveryMinutes: Int?
    public let weeklyTrainingLoad: Double?
    public let monthlyTrainingLoad: Double?
    public let optimalTrainingLoad: ClosedRange<Int>?
    public let lastValidVO2Max: Int?

    public init(
        endTime: Int, userMaximumHeartRate: Int?, epoc: Double?, vo2Max: Double?, aerobicTrainingEffect: Double?,
        anaerobicTrainingEffect: Double?, recoveryMinutes: Int?, weeklyTrainingLoad: Double?,
        monthlyTrainingLoad: Double?, optimalTrainingLoad: ClosedRange<Int>?, lastValidVO2Max: Int?
    ) {
        self.endTime = endTime
        self.userMaximumHeartRate = userMaximumHeartRate
        self.epoc = epoc
        self.vo2Max = vo2Max
        self.aerobicTrainingEffect = aerobicTrainingEffect
        self.anaerobicTrainingEffect = anaerobicTrainingEffect
        self.recoveryMinutes = recoveryMinutes
        self.weeklyTrainingLoad = weeklyTrainingLoad
        self.monthlyTrainingLoad = monthlyTrainingLoad
        self.optimalTrainingLoad = optimalTrainingLoad
        self.lastValidVO2Max = lastValidVO2Max
    }
}

/// History type 70: heart rate after a workout.
public struct WorkoutRecovery: Equatable, Sendable {
    /// `WorkoutSummary.startTime` of the workout.
    public let workoutStartTime: Int
    /// In order; nil keeps the place of an invalid reading. The interval is not documented, one second is likely.
    public let heartRate: [Int?]

    public init(workoutStartTime: Int, heartRate: [Int?]) {
        self.workoutStartTime = workoutStartTime
        self.heartRate = heartRate
    }
}
