/// A sleep or a nap as it fills up energy.
public struct EnergySleep: Equatable, Sendable {
    public enum Kind: Sendable {
        case light, deep, rem, awake
    }

    public struct Stage: Equatable, Sendable {
        public let kind: Kind
        public let start: Int
        public let end: Int

        public init(kind: Kind, start: Int, end: Int) {
            self.kind = kind
            self.start = start
            self.end = end
        }
    }

    public let stages: [Stage]
    /// The end of the main sleep is the moment of waking up.
    public let isMain: Bool
    /// Of the night of the same day.
    public let restingHeartRate: Double?
    /// 0-100, what recovery gave the HRV of that night.
    public let hrvScore: Int?
    /// The night was in the Alert state.
    public let isAlert: Bool

    public init(
        stages: [Stage], isMain: Bool, restingHeartRate: Double? = nil, hrvScore: Int? = nil, isAlert: Bool = false
    ) {
        self.stages = stages
        self.isMain = isMain
        self.restingHeartRate = restingHeartRate
        self.hrvScore = hrvScore
        self.isAlert = isAlert
    }
}

/// What energy of one day is worked out from.
public struct EnergyInput: Equatable, Sendable {
    /// With workouts. `asleep` is not used.
    public let day: DayInput
    /// The strap's stress, 0-100. May begin 10 minutes before the day.
    public let stress: [Sample]
    /// All that touch the day, also the night that begins on it.
    public let sleeps: [EnergySleep]
    public let reserve: HeartRateReserve
    /// Calm stress readings of the two weeks before, one list per day that has some.
    public let calmStress: [[Int]]

    public init(
        day: DayInput, stress: [Sample], sleeps: [EnergySleep], reserve: HeartRateReserve, calmStress: [[Int]]
    ) {
        self.day = day
        self.stress = stress
        self.sleeps = sleeps
        self.reserve = reserve
        self.calmStress = calmStress
    }
}

/// How the day goes on after midnight.
public struct EnergyState: Equatable, Codable, Sendable {
    /// The first minute that is not worked out yet, as minutes since 1970.
    var nextMinute: Int
    /// Nil while there is no value: the strap was off for too long.
    var level: Double?
    /// Before the first sleep the level is only a guess.
    var hasSlept = false
    /// When the strap was off at the night hour, as minutes since 1970.
    var missedNight: Int?
    /// Since the last sleep.
    var unwornMinutes = 0
    var afterburn = 0.0
    var lastHeartRate: Double?
    var isAlert = false
    /// At the last mornings, latest last.
    var wakeLevels: [Double] = []
}

/// Energy through the day, 0-100: sleep fills it up, effort, stress and time use it (unstrap `calculations.md` §7).
public struct Energy: Equatable, Codable, Sendable {
    public enum Rules {
        static let firstLevel = 50.0
        static let sleepGain = 0.006
        static let quietNightScore = 80.0
        /// Per minute above and below half.
        static let unwornDrain = (high: 0.0482, low: 0.0349)
        static let unwornGapMinutes = 10
        static let longestUnwornMinutes = 384
        /// Being without the strap at this hour is a night without it.
        static let nightMinute = 4 * 60
        /// Longer without any data than this, nothing is worked out for the time between.
        static let longestGapMinutes = 2880
        /// Put on again by noon, energy goes on from the usual morning.
        static let restartMinutes = 8 * 60
        static let restartNights = 7
        static let restartLevel = 80.0
        static let effortShare = 0.30
        static let activityShare = 0.20
        static let restShare = 0.10
        static let walkingSteps = 60.0
        static let livingDrain = 0.04
        static let drainPerTRIMP = 0.32
        static let afterburnKept = 0.966
        static let smallestAfterburn = 5.0
        static let steadyHeartRate = 2.0
        public static let stressReadingSeconds = 600
        static let stressMinutes = 3
        static let drainPerStress = 0.007
        static let relaxedStress = 25.0
        static let calmSteps = 10.0
        static let relaxGain = 0.00015
        static let restDrain = 0.0005
        static let alertGain = 0.5
        static let alertDrain = 1.5
        static let afterWorkoutSeconds = 20 * 60
        static let usualThreshold = 60.0
        static let thresholds = 50.0...70.0
        static let thresholdMargin = 10.0
        public static let thresholdDays = 14
        static let minimumThresholdDays = 3
        static let minimumThresholdReadings = 60
    }

    public enum Withheld: String, Codable, Sendable {
        /// Until the first sleep any number would be a guess.
        case noSleepYet
        /// No measurements, or the strap was off for too long.
        case notWorn
        /// Without it effort cannot be told from rest.
        case noMaximumHeartRate
        /// The day is from another app's export, which has no stress.
        case imported
    }

    /// Points that went away during the day.
    public struct Drained: Equatable, Codable, Sendable {
        public internal(set) var exercise = 0.0
        public internal(set) var stress = 0.0
        /// Everything else: being awake costs something too.
        public internal(set) var living = 0.0

        public var total: Double { exercise + stress + living }
    }

    /// The day for a chart: one value for every `stepSeconds` from `start` on. Nil is a gap.
    public struct Course: Equatable, Codable, Sendable {
        public static let stepSeconds = 300
        public let start: Int
        public internal(set) var values: [Double?]

        /// The points that have a value. The time is the start of its 5 minutes.
        public var samples: [Sample] {
            values.enumerated().compactMap { index, value in
                value.map { Sample(time: start + index * Self.stepSeconds, value: $0) }
            }
        }
    }

    public let day: DayNumber
    /// At the last measurement of the day. Nil when there is no value then, even if there was one earlier.
    public let latest: Int?
    /// UTC epoch seconds of `latest`.
    public let latestTime: Int?
    /// At the end of the main sleep.
    public let atWake: Int?
    public let highest: Int?
    public let lowest: Int?
    /// Points won between midnight and midnight.
    public let recharged: Double
    public let drained: Drained
    public let course: Course?
    /// The stress from which energy goes down, and whether it comes from the user's own calm readings.
    public let stressThreshold: Double
    public let isThresholdPersonal: Bool
    /// The strap was off during the night, so the day goes on from the median of the last mornings.
    public let isEstimated: Bool
    /// Unusual signals at night: sleep fills up half as much, everything costs half as much again.
    public let isAlert: Bool
    public let withheld: Withheld?

    /// A day without anything to work with.
    public init(on day: DayNumber, withheld: Withheld) {
        self.day = day
        (latest, latestTime, atWake, highest, lowest, course) = (nil, nil, nil, nil, nil, nil)
        recharged = 0
        drained = Drained()
        (stressThreshold, isThresholdPersonal) = (Rules.usualThreshold, false)
        (isEstimated, isAlert) = (false, false)
        self.withheld = withheld
    }

    /// Works out one day and what the next one starts with.
    /// - Parameter state: From the last day that had data; nil for the first one.
    /// - Returns: `calmStress` are the day's own calm readings, for `EnergyInput.calmStress` of later days.
    public static func calculate(
        _ input: EnergyInput, after state: EnergyState?
    ) -> (energy: Energy, state: EnergyState?, calmStress: [Int]) {
        let minutes = EnergyMinutes(input)
        guard let last = minutes.last else { return (Energy(on: input.day.day, withheld: .notWorn), state, []) }
        var run = EnergyRun(minutes, state: state)
        run.go(through: last)
        return (Energy(run), run.state, minutes.calmStress)
    }

    private init(_ run: EnergyRun) {
        day = run.minutes.input.day.day
        let hasValue = run.highest != nil
        func whole(_ value: Double?) -> Int? { value.map { Int($0.rounded()) } }
        latest = run.state.hasSlept ? whole(run.state.level) : nil
        latestTime = latest == nil ? nil : run.state.nextMinute * 60
        atWake = whole(run.atWake)
        highest = whole(run.highest)
        lowest = whole(run.lowest)
        recharged = run.recharged
        drained = run.drained
        course = hasValue ? run.course : nil
        stressThreshold = run.minutes.threshold
        isThresholdPersonal = run.minutes.isThresholdPersonal
        isEstimated = run.wasEstimated
        isAlert = run.state.isAlert
        withheld = hasValue ? nil : run.state.hasSlept ? .notWorn : .noSleepYet
    }
}

/// The measurements of a day by the minute, as minutes since 1970.
private struct EnergyMinutes {
    private typealias Rules = Energy.Rules

    let input: EnergyInput
    let first: Int
    /// The last one with a heart rate or in a sleep. Nil without any.
    let last: Int?
    let heartRate: [Int: Double]
    let shares: [Int: Double]
    let trimp: [Int: Double]
    let steps: [Int: Double]
    /// Index in `input.sleeps`.
    let sleep: [Int: (index: Int, kind: EnergySleep.Kind)]
    let sustained: Set<Int>
    /// The latest stress reading that counts, for awake minutes.
    let stress: [Int: Double]
    let calmStress: [Int]
    let threshold: Double
    let isThresholdPersonal: Bool
    /// The first minute after the main sleep that ended today.
    let wake: Int?

    init(_ input: EnergyInput) {
        self.input = input
        let time = input.day.time
        let first = time.lowerBound / 60
        let range = first..<(time.upperBound + 59) / 60
        self.first = first
        let heartRate = Statistics.minuteAverages(input.day.heartRate.filter(\.isHeartRate))
            .filter { range.contains($0.key) }
        self.heartRate = heartRate
        let reserve = input.reserve
        let shares = heartRate.mapValues(reserve.share(at:))
        self.shares = shares
        trimp = heartRate.mapValues(reserve.trimpPerMinute(at:))
        let steps = Dictionary(grouping: input.day.steps) { $0.time / 60 }.mapValues { $0.reduce(0) { $0 + $1.value } }
        self.steps = steps

        var sleep: [Int: (index: Int, kind: EnergySleep.Kind)] = [:]
        for (index, one) in input.sleeps.enumerated() {
            for stage in one.stages where stage.start < stage.end {
                // A minute belongs to whatever its middle lies in.
                let minutes = (stage.start + 29) / 60..<max((stage.start + 29) / 60, (stage.end + 29) / 60)
                for minute in minutes.clamped(to: range) { sleep[minute] = (index, stage.kind) }
            }
        }
        self.sleep = sleep
        last = [heartRate.keys.max(), sleep.keys.max()].compactMap(\.self).max()
        wake = input.sleeps.last { one in
            one.isMain && one.stages.last.map { time.contains($0.end) } ?? false
        }?.stages.last.map { ($0.end + 29) / 60 }
        sustained = DailyLoad.sustained(
            shares.filter { $0.value >= Rules.effortShare && sleep[$0.key] == nil }.keys.sorted())

        let readings = input.stress.filter { reading in
            !input.day.workouts.contains { $0.disturbsStress(at: reading.time) }
        }.sorted { $0.time < $1.time }
        var stress: [Int: Double] = [:]
        for reading in readings {
            // Overwritten by later readings.
            for minute in reading.time / 60..<(reading.time + Rules.stressReadingSeconds) / 60 {
                stress[minute] = reading.value
            }
        }
        self.stress = stress
        calmStress = readings.filter { reading in
            let minute = reading.time / 60
            return time.contains(reading.time) && sleep[minute] == nil && steps[minute] ?? 0 < Rules.calmSteps
                && shares[minute].map { $0 < Rules.activityShare } ?? false
        }.map { Int($0.value.rounded()) }

        let calm = input.calmStress.filter { !$0.isEmpty }
        let all = calm.flatMap(\.self)
        if calm.count >= Rules.minimumThresholdDays, all.count >= Rules.minimumThresholdReadings,
            let usual = Statistics.median(all.map(Double.init))
        {
            threshold = min(
                Rules.thresholds.upperBound, max(Rules.thresholds.lowerBound, usual + Rules.thresholdMargin))
            isThresholdPersonal = true
        } else {
            threshold = Rules.usualThreshold
            isThresholdPersonal = false
        }
    }
}

extension WorkoutInput {
    /// During the effort and for a while after it stress readings show the effort.
    fileprivate func disturbsStress(at time: Int) -> Bool {
        let tail: Int =
            switch aerobicEffect ?? 0 {
            case 4...: 90 * 60
            case 3...: 60 * 60
            default: Energy.Rules.afterWorkoutSeconds
            }
        return isActive(at: time) || end <= time && time < end + tail || isSettling(at: time)
    }

    /// The first 20 minutes after the end or in a pause.
    fileprivate func isSettling(at time: Int) -> Bool {
        let stops = [end..<end] + pauses
        return !isActive(at: time)
            && stops.contains { time >= $0.lowerBound && time < $0.lowerBound + Energy.Rules.afterWorkoutSeconds }
    }
}

/// Goes through a day minute by minute.
private struct EnergyRun {
    private typealias Rules = Energy.Rules

    private enum Cost {
        case exercise, stress
    }

    let minutes: EnergyMinutes
    var state: EnergyState
    var atWake: Double?
    var highest: Double?
    var lowest: Double?
    var recharged = 0.0
    var drained = Energy.Drained()
    var course: Energy.Course
    var wasEstimated = false
    private var stressRun = 0
    private var sleepIndex: Int?

    init(_ minutes: EnergyMinutes, state: EnergyState?) {
        self.minutes = minutes
        // Before the first measurement ever there was nothing to go down.
        let first = min(minutes.heartRate.keys.min() ?? .max, minutes.sleep.keys.min() ?? .max)
        self.state = state ?? EnergyState(nextMinute: first, level: Rules.firstLevel)
        if minutes.first - self.state.nextMinute > Rules.longestGapMinutes {
            self.state.nextMinute = minutes.first
            self.state.level = nil
            self.state.afterburn = 0
        }
        course = Energy.Course(start: minutes.first * 60, values: [])
    }

    mutating func go(through last: Int) {
        guard state.nextMinute <= last else { return }
        var gapEnd = state.nextMinute
        for minute in state.nextMinute...last {
            if minute == minutes.wake { wakeUp() }
            if minutes.sleep[minute] != nil {
                sleep(minute)
            } else if minutes.heartRate[minute] != nil {
                wear(minute)
            } else {
                // Look for its end once, at its first minute.
                if minute >= gapEnd {
                    gapEnd = minute
                    while gapEnd <= last, minutes.heartRate[gapEnd] == nil, minutes.sleep[gapEnd] == nil { gapEnd += 1 }
                    gapLength = gapEnd - minute
                }
                if gapLength >= Rules.unwornGapMinutes { takeOff(minute) }
                stressRun = 0
            }
            state.nextMinute = minute + 1
            record(minute)
        }
        if last + 1 == minutes.wake { wakeUp() }
    }

    private var gapLength = 0

    // MARK: - One minute

    private mutating func sleep(_ minute: Int) {
        guard let (index, kind) = minutes.sleep[minute] else { return }
        let sleep = minutes.input.sleeps[index]
        if sleepIndex != index {
            sleepIndex = index
            state.isAlert = sleep.isAlert
        }
        state.hasSlept = true
        state.unwornMinutes = 0
        state.missedNight = nil
        state.afterburn = 0
        stressRun = 0
        let level = state.level ?? Rules.firstLevel
        state.level = level
        let weight =
            switch kind {
            case .deep: 1.0
            case .light: 0.8
            case .rem: 0.65
            case .awake: 0.1
            }
        // A calmer heart recharges better.
        var relaxation = 1.0
        if let heartRate = minutes.heartRate[minute], let resting = sleep.restingHeartRate {
            relaxation = min(1.2, max(0.5, 1.2 - 0.04 * (heartRate - resting)))
        }
        let hrv = min(1.1, max(0.6, 0.75 + 0.25 * Double(sleep.hrvScore ?? 80) / Rules.quietNightScore))
        gain(Rules.sleepGain * weight * relaxation * hrv * (100 - level), at: minute)
        state.lastHeartRate = minutes.heartRate[minute]
    }

    private mutating func takeOff(_ minute: Int) {
        state.unwornMinutes += 1
        state.afterburn = 0
        state.lastHeartRate = nil
        // By the clock of this day; a change of the clocks in the night before does not matter here.
        let clock = ((minute - minutes.first) % 1440 + 1440) % 1440
        let isNight = clock == Rules.nightMinute
        if isNight { state.missedNight = minute }
        if isNight || state.unwornMinutes >= Rules.longestUnwornMinutes { state.level = nil }
        guard let level = state.level else { return }
        drain(level >= 50 ? Rules.unwornDrain.high : Rules.unwornDrain.low, at: minute)
    }

    private mutating func wear(_ minute: Int) {
        guard let heartRate = minutes.heartRate[minute], let share = minutes.shares[minute] else { return }
        defer { state.lastHeartRate = heartRate }
        // Back on later than that, the morning value says nothing anymore: energy waits for the next sleep.
        if state.level == nil, state.hasSlept, let night = state.missedNight,
            minute - night < Rules.restartMinutes
        {
            state.level = Statistics.median(state.wakeLevels) ?? Rules.restartLevel
            wasEstimated = true
            state.unwornMinutes = 0
        }
        state.missedNight = nil
        guard let level = state.level else { return }

        let middle = minute * 60 + 30
        let steps = minutes.steps[minute] ?? 0
        let isInWorkout = minutes.input.day.workouts.contains { $0.isActive(at: middle) }
        let isAfterWorkout = !isInWorkout && minutes.input.day.workouts.contains { $0.isSettling(at: middle) }
        let isMoving = steps >= 1 || isInWorkout || isAfterWorkout
        let effort = Rules.drainPerTRIMP * (minutes.trimp[minute] ?? 0)

        let isExercise = share >= Rules.effortShare && isMoving || minutes.sustained.contains(minute)
        if isExercise {
            state.afterburn += minutes.trimp[minute] ?? 0
        } else {
            state.afterburn *= Rules.afterburnKept
        }
        let isSteady = state.lastHeartRate.map { heartRate <= $0 + Rules.steadyHeartRate } ?? true
        let stress = minutes.stress[minute]
        let isStressed = !isInWorkout && !isAfterWorkout && (stress ?? 0) >= minutes.threshold
        stressRun = isStressed ? stressRun + 1 : 0

        if isExercise {
            drain(Rules.livingDrain, and: effort, as: .exercise, at: minute)
        } else if state.afterburn > Rules.smallestAfterburn, isSteady {
            drain(Rules.livingDrain, at: minute)
        } else if share >= Rules.activityShare && isMoving || steps >= Rules.walkingSteps {
            drain(Rules.livingDrain, and: effort, as: .exercise, at: minute)
        } else if isInWorkout || isAfterWorkout {
            if share < Rules.restShare {
                drain(Rules.restDrain * level, at: minute)
            } else {
                drain(Rules.livingDrain, and: isInWorkout ? effort : 0, as: .exercise, at: minute)
            }
        } else if let stress, stressRun >= Rules.stressMinutes {
            drain(
                Rules.livingDrain, and: Rules.drainPerStress * (stress - minutes.threshold), as: .stress, at: minute)
        } else if let stress, stress < Rules.relaxedStress, steps < Rules.calmSteps, share < Rules.activityShare {
            gain(Rules.relaxGain * (100 - level), at: minute)
        } else {
            drain(Rules.restDrain * level, at: minute)
        }
    }

    private mutating func wakeUp() {
        guard let level = state.level else { return }
        atWake = level
        state.wakeLevels = (state.wakeLevels + [level]).suffix(Rules.restartNights)
    }

    // MARK: - Counting

    private func isToday(_ minute: Int) -> Bool { minute >= minutes.first && state.hasSlept }

    private mutating func gain(_ points: Double, at minute: Int) {
        guard let level = state.level else { return }
        let new = min(100, level + points * (state.isAlert ? Rules.alertGain : 1))
        state.level = new
        if isToday(minute) { recharged += new - level }
    }

    private mutating func drain(_ living: Double, and extra: Double = 0, as cost: Cost = .exercise, at minute: Int) {
        guard let level = state.level else { return }
        let factor = state.isAlert ? Rules.alertDrain : 1
        let total = min(level, (living + extra) * factor)
        state.level = level - total
        guard isToday(minute) else { return }
        // What is left of the last points goes to living first.
        let forLiving = min(total, living * factor)
        drained.living += forLiving
        switch cost {
        case .exercise: drained.exercise += total - forLiving
        case .stress: drained.stress += total - forLiving
        }
    }

    private mutating func record(_ minute: Int) {
        guard minute >= minutes.first else { return }
        let level = state.hasSlept ? state.level : nil
        let slot = (minute - minutes.first) * 60 / Energy.Course.stepSeconds
        while course.values.count <= slot { course.values.append(nil) }
        course.values[slot] = level.map { ($0 * 10).rounded() / 10 }
        guard let level else { return }
        highest = max(highest ?? level, level)
        lowest = min(lowest ?? level, level)
    }
}
