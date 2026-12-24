import HelioAnalytics
import HelioProtocol
import HelioStore

/// A training of the strap with its records as they are in the database.
public struct StoredTraining: Equatable, Sendable {
    /// In order of time, never empty.
    public let records: [StoredWorkout]
    /// Records of it the user cut off whole.
    public let cutOut: [StoredWorkout]
    public let training: StrapTraining
    /// Measured in the part the user kept.
    fileprivate(set) var cutAverage: Double?

    init(records: [StoredWorkout], cutOut: [StoredWorkout] = [], training: StrapTraining) {
        self.records = records
        self.cutOut = cutOut
        self.training = training
    }

    public var start: Int { training.start }

    /// What it was. Nil: nobody knows.
    public var kind: WorkoutKindLabel? { .best(records.compactMap(\.kind)) }

    /// Who the user trained with. Also from a record that came to it later or was cut off. Nil: not marked.
    public var company: WorkoutCompany? { (records + cutOut).lazy.compactMap(\.company).first }

    /// For `HelioDatabase.setKind(_:source:of:)`.
    public var reference: WorkoutReference { .strap((records + cutOut).map(\.summary.startTime)) }

    /// All of it came from another app's export.
    public var isImported: Bool { records.allSatisfy(\.isImported) }

    /// The user kept only a part of it, so the totals of the strap do not fit.
    public var isCut: Bool { records.contains { $0.window != nil } }

    /// The strap's own when all of it counts; of a training in pieces, each counts for as long as it lasted.
    public var averageHeartRate: Double? {
        if isCut { return cutAverage }
        if records.count == 1 { return records[0].summary.averageHeartRate.map(Double.init) }
        var (sum, seconds) = (0.0, 0)
        for (record, activity) in zip(records, training.records) {
            guard let average = record.summary.averageHeartRate, let active = activity.activeSeconds else { continue }
            sum += Double(average * active)
            seconds += active
        }
        return seconds == 0 ? nil : sum / Double(seconds)
    }
}

/// What the strap recorded, split into trainings and everyday movement. Nothing is removed from the database, and what
/// the user deleted is in neither.
public struct StoredTrainings: Equatable, Sendable {
    /// Oldest first.
    public let trainings: [StoredTraining]
    public let hidden: [StoredWorkout]

    /// - Parameters:
    ///   - minutes: Activity minutes by the start of the workout.
    ///   - reserves: By the day a workout started on.
    public init(
        _ all: [StoredWorkout], minutes: [Int: [ActivityMinute]] = [:],
        reserves: [DayNumber: HeartRateReserve] = [:]
    ) {
        let workouts = all.filter { !$0.isDeleted }
        let found = StrapTrainings(
            workouts.map { workout in
                StrapActivity(
                    workout, minutes: minutes[workout.summary.startTime] ?? [], reserve: reserves[workout.day])
            })
        let stored = Dictionary(workouts.map { ($0.summary.startTime, $0) }) { first, _ in first }
        trainings = found.trainings.map { training in
            StoredTraining(
                records: training.records.compactMap { stored[$0.recordedStart] },
                cutOut: training.cutOut.compactMap { stored[$0.recordedStart] }, training: training)
        }
        hidden = found.hidden.compactMap { stored[$0.recordedStart] }
    }

    init(trainings: [StoredTraining], hidden: [StoredWorkout]) {
        self.trainings = trainings
        self.hidden = hidden
    }
}

extension HelioDatabase {
    /// Trainings and other records of the strap that started on these local days, told apart as for the daily load.
    /// Until the results of a day are worked out nothing there is hidden for lack of effort.
    public func strapTrainings(in days: ClosedRange<CalendarDay>) async throws -> StoredTrainings {
        // A training at either end may have a record on the day next to it.
        let wider = CalendarDay(DayNumber(days.lowerBound) - 1)...CalendarDay(DayNumber(days.upperBound) + 1)
        let workouts = try await workouts(in: wider)
        var minutes: [Int: [ActivityMinute]] = [:]
        for workout in workouts {
            minutes[workout.summary.startTime] = try await records(.activity, in: workout.minutes)
        }
        let reserves: [CalendarDay: HeartRateReserve] = try await results(
            kind: DailyResults.Kind.reserve.rawValue, in: wider, version: DailyResults.version)
        let all = StoredTrainings(
            workouts, minutes: minutes,
            reserves: Dictionary(uniqueKeysWithValues: reserves.map { (DayNumber($0), $1) }))
        let asked = DayNumber(days.lowerBound)...DayNumber(days.upperBound)
        var trainings = all.trainings.filter { asked.contains($0.records[0].day) }
        for index in trainings.indices where trainings[index].isCut {
            let heartRate = try await heartRate(of: trainings[index])
            trainings[index].cutAverage = WorkoutInput(trainings[index], heartRate: heartRate)
                .flatMap { WorkoutFigures($0, maximum: nil).averageHeartRate }
        }
        return StoredTrainings(
            trainings: trainings,
            hidden: all.hidden.filter { asked.contains($0.day) })
    }

    /// Every reading of its records: about one a second from the strap, one a minute or fewer from an import.
    public func heartRate(of training: StoredTraining) async throws -> [Sample] {
        var samples: [Sample] = []
        for record in training.records {
            if record.isImported {
                samples += try await records(.activity, in: record.minutes).heartRateSamples
            } else if let detail = try await workoutDetail(startingAt: record.summary.startTime) {
                samples += detail.heartRate.map(Sample.init)
            }
        }
        return samples
    }
}

extension StoredWorkout {
    /// Local day of the start.
    var day: DayNumber { DayNumber(rawValue: (summary.startTime + summary.utcOffset) / 86_400) }

    /// The activity minutes it covers, whole.
    var minutes: Range<Int> {
        let start = summary.startTime / 60 * 60
        return start..<max(start, endTime ?? start)
    }
}

extension StrapActivity {
    init(_ workout: StoredWorkout, minutes: [ActivityMinute], reserve: HeartRateReserve?) {
        let sport = workout.summary.sportType
        self.init(
            start: workout.summary.startTime, activeSeconds: workout.summary.totalSeconds,
            recordingEnd: workout.endTime, sport: sport == WorkoutSport.detectedActivity ? nil : sport,
            heartRate: minutes.heartRateSamples, steps: minutes.stepSamples, reserve: reserve,
            window: workout.window,
            // Who names a training, its time or its company says that it was one.
            confirmation: workout.manualLabel.map { .init(kind: $0.kind?.rawValue) }
                ?? (workout.window == nil && workout.company == nil ? nil : .init()))
    }
}

extension WorkoutInput {
    /// The heart rate of every record, with the time between them as pauses. Nil when nobody knows when it ended.
    /// - Parameter heartRate: Of `HelioDatabase.heartRate(of:)`.
    public init?(_ training: StoredTraining, heartRate: [Sample]) {
        let training = training.training
        guard let end = training.end, end > training.start else { return nil }
        self.init(
            start: training.start, end: end, pauses: training.pauses,
            heartRate: heartRate)
    }
}
