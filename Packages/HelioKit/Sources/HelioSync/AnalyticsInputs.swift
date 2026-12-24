import HelioAnalytics
import HelioProtocol
import HelioStore

// Database records as HelioAnalytics takes them. What was not measured is left out, never 0.

extension DayNumber {
    public init(_ day: CalendarDay) { self.init(rawValue: day.number) }
}

extension CalendarDay {
    public init(_ day: DayNumber) { self.init(number: day.rawValue) }
}

extension SleepSession {
    public init(_ sleep: SleepRecord.MainSleep) {
        self.init(
            start: sleep.start, end: sleep.end,
            stages: sleep.stages.map { Stage(start: $0.start, end: $0.end, isAwake: $0.kind == .awake) },
            lightMinutes: sleep.lightMinutes, deepMinutes: sleep.deepMinutes, remMinutes: sleep.remMinutes,
            awakeMinutes: sleep.awakeMinutes, score: sleep.score)
    }
}

extension SleepRecord.Nap {
    /// Without stages a nap counts from start to end.
    public var minutesAsleep: Int {
        guard !stages.isEmpty else { return (end - start) / 60 }
        return stages.filter { $0.kind != .awake }.reduce(0) { $0 + $1.end - $1.start } / 60
    }
}

extension SleepRecord {
    /// Nil without naps.
    public var napMinutes: Int? {
        naps.isEmpty ? nil : naps.reduce(0) { $0 + $1.minutesAsleep }
    }

    var periods: [Range<Int>] {
        ([mainSleep.map { ($0.start, $0.end) }].compactMap(\.self) + naps.map { ($0.start, $0.end) })
            .filter { $0 < $1 }.map { $0..<$1 }
    }
}

extension Sequence<ActivityMinute> {
    var heartRateSamples: [Sample] {
        compactMap { minute in minute.heartRate.map { Sample(time: minute.time, value: Double($0)) } }
    }

    var stepSamples: [Sample] {
        compactMap { minute in minute.steps.map { Sample(time: minute.time, value: Double($0)) } }
    }
}

extension Sample {
    init(_ reading: WorkoutDetail.HeartRate) { self.init(time: reading.time / 1000, value: Double(reading.bpm)) }
}

extension UserProfile {
    /// On a day of `year`.
    public func age(in year: Int) -> Int? { birthYear.map { year - $0 } }

    var analyticsSex: HelioAnalytics.Sex? {
        switch sex {
        case .female: .female
        case .male: .male
        case nil: nil
        }
    }
}

extension ResultsUpdate {
    /// Heart rate comes from the activity minutes, which cover every minute the strap was worn.
    func nightInput(_ record: SleepRecord) throws -> NightInput? {
        guard let sleep = record.mainSleep, sleep.start < sleep.end else { return nil }
        let time = sleep.start..<sleep.end
        return NightInput(
            day: DayNumber(record.day), sleep: SleepSession(sleep),
            heartRate: try records(.activity, in: time).heartRateSamples,
            rmssd: try records(.hrvRMSSD, in: time).map { Sample(time: $0.time, value: $0.milliseconds) },
            skinTemperature: try records(.skinTemperature, in: time).compactMap { minute in
                minute.skinCelsius.map { Sample(time: minute.time, value: $0) }
            },
            breathingRate: try records(.breathRate, in: time).map {
                Sample(time: $0.time, value: Double($0.breathsPerMinute))
            },
            bloodOxygen: try records(.sleepSpO2, in: time).map { Sample(time: $0.time, value: Double($0.percent)) })
    }

    /// Without workouts, see `addingWorkouts(to:reserves:)`. Nil for a day without activity records.
    /// - Parameter sleep: Also of the next day, whose night may begin on this one.
    func dayInput(_ day: DayNumber, sleep: [SleepRecord]) throws -> DayInput? {
        guard let time = try timeRange(of: CalendarDay(day)) else { return nil }
        let minutes = try records(.activity, in: time)
        return DayInput(
            day: day, time: time, heartRate: minutes.heartRateSamples, steps: minutes.stepSamples,
            asleep: sleep.flatMap(\.periods).filter { $0.overlaps(time) })
    }

    /// Workouts of the phone and trainings of the strap. Whatever else the strap recorded is everyday movement.
    func addingWorkouts(to input: DayInput, reserves: [DayNumber: HeartRateReserve]) throws -> DayInput {
        // One that began the day before may go on after midnight, and one may be told only by what came after it.
        let days = CalendarDay(input.day - 1)...CalendarDay(input.day + 1)
        // The phone's come first: where both recorded, its readings count. A minute never counts twice.
        let phone = try phoneWorkouts(in: days)
        let recorded = try phone.map { workout in
            WorkoutInput(workout, heartRate: try phoneWorkoutHeartRate(startingAt: workout.workout.startTime))
        }
        // What the user cut off a workout is not a training in the strap's record of it either.
        let cuts = phone.flatMap { [$0.workout.startTime..<$0.start, $0.end..<$0.endTime] }.filter { !$0.isEmpty }
        let synced = try self.workouts(in: days).filter { !$0.isDeleted }
        let trainings = StrapTrainings(
            try synced.map { workout in
                StrapActivity(
                    workout, minutes: try records(.activity, in: workout.minutes), reserve: reserves[workout.day])
            })
        let effects = Dictionary(
            synced.map { ($0.summary.startTime, $0.effect?.aerobicTrainingEffect ?? $0.summary.aerobicTrainingEffect) }
        ) { first, _ in first }
        let trained = try trainings.trainings.flatMap(\.records).flatMap { record -> [WorkoutInput] in
            guard let end = record.end, end > record.start else { return [] }
            let heartRate = (try workoutDetail(startingAt: record.recordedStart)?.heartRate ?? []).map(Sample.init)
            let parts = cuts.reduce([record.start..<end]) { parts, cut in parts.flatMap { $0.without(cut) } }
            // The effect is of the whole record.
            let isWhole = record.end == record.recordedEnd && parts == [record.recordedStart..<end]
            let effect = isWhole ? effects[record.recordedStart] ?? nil : nil
            return parts.map {
                WorkoutInput(start: $0.lowerBound, end: $0.upperBound, heartRate: heartRate, aerobicEffect: effect)
            }
        }
        let time = input.time
        return DayInput(
            day: input.day, time: time, heartRate: input.heartRate, steps: input.steps, asleep: input.asleep,
            workouts: (recorded + trained).filter { $0.start < time.upperBound && $0.end > time.lowerBound })
    }

    /// With the readings just before the day, which still count in its first minutes.
    func stress(for input: DayInput) throws -> [Sample] {
        let time = input.time.lowerBound - Energy.Rules.stressReadingSeconds..<input.time.upperBound
        return try records(.stress, in: time).map { Sample(time: $0.time, value: Double($0.stress)) }
    }
}

extension SleepRecord {
    /// - Parameters:
    ///   - night: Of the same day. Nil: not worked out yet, the sleep then counts as a usual one.
    ///   - recovery: Of the same day.
    func energySleeps(night: Night?, recovery: Recovery?) -> [EnergySleep] {
        func sleep(_ stages: [SleepStage], _ start: Int, _ end: Int, isMain: Bool) -> EnergySleep {
            EnergySleep(
                // Without stages all of it is light sleep.
                stages: stages.isEmpty
                    ? [.init(kind: .light, start: start, end: end)]
                    : stages.map { .init(kind: .init($0.kind), start: $0.start, end: $0.end) },
                isMain: isMain, restingHeartRate: night?.restingHeartRate,
                hrvScore: recovery?.contributor(.hrv)?.score, isAlert: recovery?.signals == .alert)
        }
        return [mainSleep.map { sleep($0.stages, $0.start, $0.end, isMain: true) }].compactMap(\.self)
            + naps.map { sleep($0.stages, $0.start, $0.end, isMain: false) }
    }
}

extension EnergySleep.Kind {
    init(_ kind: SleepStage.Kind) {
        switch kind {
        case .light: self = .light
        case .deep: self = .deep
        case .rem: self = .rem
        case .awake: self = .awake
        }
    }
}

extension VO2Max.Reading {
    /// Nil when the strap said nothing about it after this workout.
    init?(_ workout: StoredWorkout) {
        let measured = workout.effect?.vo2Max ?? workout.summary.vo2Max.map(Double.init)
        let lastValid = workout.effect?.lastValidVO2Max.map(Double.init)
        guard measured != nil || lastValid != nil else { return nil }
        self.init(day: workout.day, measured: measured, lastValid: lastValid)
    }
}

extension VO2Max.Person {
    init(_ profile: UserProfile?, year: Int) {
        self.init(
            age: profile?.age(in: year), sex: profile?.analyticsSex, heightCentimetres: profile?.heightCentimetres,
            weightKilograms: profile?.weightKilograms)
    }
}

extension Range<Int> {
    fileprivate func without(_ cut: Range<Int>) -> [Range<Int>] {
        guard overlaps(cut) else { return [self] }
        return [lowerBound..<Swift.max(lowerBound, cut.lowerBound), Swift.min(upperBound, cut.upperBound)..<upperBound]
            .filter { !$0.isEmpty }
    }
}
