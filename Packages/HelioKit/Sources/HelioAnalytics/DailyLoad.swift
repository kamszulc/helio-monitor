import Foundation

/// A recorded workout, from the phone or the strap. Times are UTC epoch seconds, ends are exclusive.
public struct WorkoutInput: Equatable, Sendable {
    public let start: Int
    /// For the strap `WorkoutEffect.endTime`, else `StrapWorkout.endTime`: its recording goes on after the end.
    public let end: Int
    public let pauses: [Range<Int>]
    /// The workout's own recording. May reach beyond the workout and needs no order.
    public let heartRate: [Sample]
    /// The strap's aerobic training effect, 0 to 5.
    public let aerobicEffect: Double?

    public init(
        start: Int, end: Int, pauses: [Range<Int>] = [], heartRate: [Sample] = [], aerobicEffect: Double? = nil
    ) {
        self.start = start
        self.end = end
        self.pauses = pauses
        self.heartRate = heartRate
        self.aerobicEffect = aerobicEffect
    }

    func contains(_ time: Int) -> Bool { time >= start && time < end }
    func isPaused(at time: Int) -> Bool { contains(time) && pauses.contains { $0.contains(time) } }
    func isActive(at time: Int) -> Bool { contains(time) && !isPaused(at: time) }
}

/// What was measured around one day. Lists may reach beyond the day and need no order.
public struct DayInput: Equatable, Sendable {
    public let day: DayNumber
    /// Local midnight to local midnight in UTC epoch seconds: 23 or 25 hours when the clocks change.
    public let time: Range<Int>
    /// At any spacing, only while the strap was worn.
    public let heartRate: [Sample]
    /// Steps per minute. Leave out minutes with an unknown number.
    public let steps: [Sample]
    /// Sleeps and naps.
    public let asleep: [Range<Int>]
    public let workouts: [WorkoutInput]

    public init(
        day: DayNumber, time: Range<Int>, heartRate: [Sample] = [], steps: [Sample] = [], asleep: [Range<Int>] = [],
        workouts: [WorkoutInput] = []
    ) {
        self.day = day
        self.time = time
        self.heartRate = heartRate
        self.steps = steps
        self.asleep = asleep
        self.workouts = workouts
    }
}

/// Training load of a day as TRIMP (unstrap `calculations.md` §8). For today it is the total so far.
public struct DailyLoad: Equatable, Codable, Sendable {
    public enum Rules {
        /// Everyday minutes count from this share of the reserve with any step...
        static let movingShare = 0.35
        /// ...or from this one at a walk.
        static let walkingShare = 0.20
        static let walkingSteps = 60.0
        /// And only when this many of the last `recentMinutes`, itself included, pass too.
        static let recentPasses = 3
        static let recentMinutes = 5
        /// Whatever the steps, this many minutes in a row at this share count, such as cycling.
        static let sustainedShare = 0.30
        static let sustainedMinutes = 10
        /// The heart is still settling after a workout; that is not a new effort.
        static let afterWorkoutSeconds = 20 * 60
        /// A day with less was mostly spent without the strap.
        public static let minimumHeartRateMinutes = 480
    }

    public let day: DayNumber
    public let workouts: Double
    /// Effort outside workouts.
    public let everyday: Double
    /// Minutes of the day with a heart rate.
    public let heartRateMinutes: Int
    /// Workout minutes without a heart rate. They add nothing, so above 0 the load is an underestimate.
    public let missingWorkoutMinutes: Int
    /// Whether the day may shape fitness and fatigue: worn for 8 hours, or a workout was measured.
    public let isWorn: Bool
    /// The parts of `workouts`, in order of time.
    public let trainings: [MeasuredTraining]

    public var total: Double { workouts + everyday }
    public var strain: Double { Self.strain(trimp: total) }

    /// 0 to 21 on a fixed curve, so the same number always means the same load.
    public static func strain(trimp: Double) -> Double { 21 * (1 - exp(-trimp / 180)) }

    /// Nil for a day without any heart rate: that is no data, not a day of rest.
    public init?(_ input: DayInput, reserve: HeartRateReserve) {
        let heartRate = Statistics.minuteAverages(input.heartRate.filter(\.isHeartRate))
        let recordings = input.workouts.map { workout in
            (
                workout: workout,
                minutes: Statistics.minuteAverages(
                    workout.heartRate.filter { $0.isHeartRate && workout.isActive(at: $0.time) })
            )
        }
        let everydayMinutes = Self.everydayMinutes(input, heartRate: heartRate, reserve: reserve)

        var trainings = MeasuredTraining.periods(of: input.workouts, in: input.time)
        var workouts = 0.0
        var everyday = 0.0
        var measured = 0
        var measuredInWorkouts = 0
        var missing = 0
        // A minute belongs to whatever its middle lies in.
        for minute in input.time.lowerBound / 60..<(input.time.upperBound + 59) / 60 {
            let middle = Self.middle(minute)
            let during = recordings.filter { $0.workout.contains(middle) }
            // A pause wins over another recording of the same time, and is not everyday effort either.
            let isWorkout = !during.isEmpty && !during.contains { $0.workout.isPaused(at: middle) }
            let recorded = isWorkout ? during.lazy.compactMap { $0.minutes[minute] }.first : nil
            guard let bpm = recorded ?? heartRate[minute] else {
                if isWorkout { missing += 1 }
                continue
            }
            measured += 1
            if isWorkout {
                measuredInWorkouts += 1
                workouts += reserve.trimpPerMinute(at: bpm)
                if let index = trainings.lastIndex(where: { $0.start <= middle }) {
                    trainings[index].addMinute(at: bpm, reserve: reserve)
                }
            } else if during.isEmpty, everydayMinutes.contains(minute) {
                everyday += reserve.trimpPerMinute(at: bpm)
            }
        }
        guard measured > 0 else { return nil }
        day = input.day
        self.workouts = workouts
        self.everyday = everyday
        heartRateMinutes = measured
        missingWorkoutMinutes = missing
        self.trainings = trainings
        isWorn = measured >= Rules.minimumHeartRateMinutes || measuredInWorkouts > 0
    }

    private static func middle(_ minute: Int) -> Int { minute * 60 + 30 }

    /// Minutes that count outside workouts. A minute without a heart rate never passes and ends a sustained run.
    private static func everydayMinutes(
        _ input: DayInput, heartRate: [Int: Double], reserve: HeartRateReserve
    ) -> Set<Int> {
        let steps = Dictionary(grouping: input.steps) { $0.time / 60 }
            .mapValues { $0.reduce(0) { $0 + $1.value } }
        let awake = heartRate.filter { minute, _ in !input.asleep.contains { $0.contains(middle(minute)) } }
            .mapValues(reserve.share(at:))

        let moving = Set(
            awake.filter { minute, share in
                guard let steps = steps[minute] else { return false }
                return steps >= 1 && share >= Rules.movingShare
                    || steps >= Rules.walkingSteps && share >= Rules.walkingShare
            }.keys)
        let counted = moving.filter { minute in
            (minute - Rules.recentMinutes + 1...minute).count(where: moving.contains) >= Rules.recentPasses
        }

        let raised = awake.filter { minute, share in
            share >= Rules.sustainedShare
                && !input.workouts.contains {
                    middle(minute) >= $0.start && middle(minute) < $0.end + Rules.afterWorkoutSeconds
                }
        }.keys.sorted()
        return counted.union(sustained(raised))
    }

    /// Minutes that lie in runs of at least `Rules.sustainedMinutes`. `raised` is in order of time.
    static func sustained(_ raised: [Int]) -> Set<Int> {
        var counted: Set<Int> = []
        var run: [Int] = []
        for minute in raised {
            if let last = run.last, minute != last + 1 { run = [] }
            run.append(minute)
            if run.count == Rules.sustainedMinutes {
                counted.formUnion(run)
            } else if run.count > Rules.sustainedMinutes {
                counted.insert(minute)
            }
        }
        return counted
    }
}
