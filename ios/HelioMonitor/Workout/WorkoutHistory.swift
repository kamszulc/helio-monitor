import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// One workout, whoever recorded it.
struct WorkoutEntry: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let isPhone: Bool
        let start: Int
    }

    let phone: StoredPhoneWorkout?
    /// The training the strap recorded, possibly in pieces. Never nil without `phone`.
    let training: StoredTraining?
    /// What the strap recorded of the same workout: the training and pieces too small for one.
    let strap: [StoredWorkout]
    /// Worked out from the heart rate, for a workout of the phone the strap counted no calories for.
    var estimatedCalories: Int?

    init(phone: StoredPhoneWorkout, training: StoredTraining? = nil, others: [StoredWorkout] = []) {
        self.phone = phone
        self.training = training
        strap = ((training?.records ?? []) + others).sorted { $0.summary.startTime < $1.summary.startTime }
    }

    init(_ training: StoredTraining) {
        phone = nil
        self.training = training
        strap = training.records
    }

    /// Local day it belongs to: of the recording, at the offset it was recorded with.
    var day: DayNumber {
        let time =
            phone.map { $0.workout.startTime + $0.workout.utcOffset }
            ?? training?.records.first.map { $0.summary.startTime + $0.summary.utcOffset } ?? 0
        return DayNumber(rawValue: time / 86_400)
    }

    /// Of the recording, so it stays the same when the user cuts the workout.
    var id: ID { ID(isPhone: phone != nil, start: phone?.workout.startTime ?? training?.training.recordedStart ?? 0) }
    var start: Int { phone?.start ?? training?.start ?? 0 }
    var end: Int? { phone?.end ?? training?.training.end }

    /// Seconds, as stored with the recording `start` is of.
    var utcOffset: Int { phone?.workout.utcOffset ?? training?.records.first?.summary.utcOffset ?? 0 }

    /// For changes in the database.
    var reference: WorkoutReference {
        phone.map { .phone($0.workout.startTime) } ?? training?.reference ?? .strap([])
    }

    /// Every record of the strap that goes with it when it is deleted, by its start.
    var strapStarts: [Int] { (strap + (training?.cutOut ?? [])).map(\.summary.startTime) }

    /// All there is to choose from. Nil when nobody knows the end.
    var recorded: Range<Int>? {
        let start = id.start
        guard let end = phone?.endTime ?? training?.training.recordedEnd, end - start > WorkoutTimeEditor.shortest
        else { return nil }
        return start..<end
    }

    /// The user kept only a part, so what the strap counted for the whole does not fit.
    var isCut: Bool { phone.map { $0.window != nil } ?? training?.isCut ?? false }

    /// What it was. What was said about the workout of the phone comes before the same source at the strap's.
    var kind: WorkoutKindLabel? {
        .best((phone?.labels ?? []) + strap.compactMap(\.kind))
    }

    /// Who it was with. The mark at the workout of the phone counts for both recordings. Nil: not marked.
    var company: WorkoutCompany? {
        phone?.company ?? training?.company ?? strap.lazy.compactMap(\.company).first
    }

    /// As the strap calls it. Nil when it only noticed movement.
    var sport: String? {
        strap.map(\.summary.sportType).first { $0 != WorkoutSport.detectedActivity && WorkoutSport.isKnown($0) }
            .map(WorkoutSport.name(for:))
    }

    /// The sport where the kind says less.
    var unusualSport: String? { [nil, .other].contains(kind?.kind) ? sport : nil }

    /// Name of the kind, or that there is none.
    var title: String { (kind?.kind).title }

    /// From a Zepp export. The strap and the phone recorded nothing of it.
    var isImported: Bool { phone == nil && !strap.isEmpty && strap.allSatisfy(\.isImported) }

    /// Nil when nobody knows it, and for everything the strap recorded.
    var distanceMetres: Double? {
        let distances = strap.compactMap(\.distanceMetres)
        return isCut || distances.isEmpty || distances.count != strap.count ? nil : distances.reduce(0, +)
    }

    var source: String {
        if isImported { return localized(.Workout.entrySourceZepp) }
        if phone == nil { return localized(.Workout.entrySourceStrap) }
        return strap.isEmpty ? localized(.Workout.entrySourcePhone) : localized(.Workout.entrySourceBoth)
    }

    /// Without pauses. Nil when the strap does not say when the workout ended.
    var activeSeconds: Int? {
        guard let phone else { return training?.training.activeSeconds }
        return WorkoutFigures(WorkoutInput(phone, heartRate: []), maximum: nil).activeSeconds
    }

    var averageHeartRate: Double? { phone == nil ? training?.averageHeartRate : phone?.averageHeartRate }

    /// The strap's own numbers, for a workout only the strap recorded.
    var highestHeartRate: Double? {
        phone == nil && !isCut ? strap.compactMap(\.summary.maximumHeartRate).max().map(Double.init) : nil
    }

    /// As the strap counted them. Nil when a piece has none or the workout has a different time, and when a record of
    /// the strap lies within an imported one: both counted the same minutes.
    var calories: Int? {
        let calories = strap.compactMap(\.summary.calories)
        guard !isCut, !strap.isEmpty, Set(strap.map(\.isImported)).count == 1, calories.count == strap.count,
            phone == nil || strap.count == 1
        else {
            return nil
        }
        return calories.reduce(0, +)
    }

    /// The strap's where it has them, else the estimate. Nil: nobody knows.
    var shownCalories: (value: Int, isEstimate: Bool)? {
        calories.map { ($0, false) } ?? estimatedCalories.map { ($0, true) }
    }
}

/// The list of workouts: from the phone and from the strap, each one once.
struct WorkoutHistory: Sendable {
    /// Newest first.
    let entries: [WorkoutEntry]
    /// How many records of the strap are not shown, because they were everyday movement.
    let hiddenCount: Int

    /// A workout recorded on the phone is always shown.
    /// - Parameters:
    ///   - days: Only what belongs to these days. The sources may reach beyond them, so that two recordings of one
    ///     workout on both sides of midnight stay one.
    ///   - estimates: Calories by the start of the recording of the phone.
    init(
        phone: [StoredPhoneWorkout], strap: StoredTrainings, days: ClosedRange<DayNumber>? = nil,
        estimates: [Int: Int] = [:]
    ) {
        func match(_ start: Int, _ end: Int?) -> Int? {
            phone.workout(recordedFrom: start, to: end)?.workout.startTime
        }
        let trainings = Dictionary(grouping: strap.trainings) {
            match($0.training.recordedStart, $0.training.recordedEnd)
        }
        let others = Dictionary(grouping: strap.hidden) { match($0.summary.startTime, $0.endTime) }
        let recorded = phone.map { phone in
            let start = phone.workout.startTime
            let found = trainings[start] ?? []
            return WorkoutEntry(
                phone: phone, training: found.first,
                others: found.dropFirst().flatMap(\.records) + (others[start] ?? []))
        }
        var all = (recorded + (trainings[nil] ?? []).map(WorkoutEntry.init)).sorted { $0.start > $1.start }
        for index in all.indices where all[index].phone != nil {
            all[index].estimatedCalories = estimates[all[index].id.start]
        }
        func isAsked(_ day: DayNumber) -> Bool { days?.contains(day) ?? true }
        entries = all.filter { isAsked($0.day) }
        hiddenCount = (others[nil] ?? []).count {
            isAsked(DayNumber(rawValue: ($0.summary.startTime + $0.summary.utcOffset) / 86_400))
        }
    }

    private init(entries: [WorkoutEntry], hiddenCount: Int) {
        self.entries = entries
        self.hiddenCount = hiddenCount
    }

    /// The list until it is read again.
    func without(_ id: WorkoutEntry.ID) -> WorkoutHistory {
        WorkoutHistory(entries: entries.filter { $0.id != id }, hiddenCount: hiddenCount)
    }

    /// - Parameter days: Nil for all there is in the database.
    static func load(
        from data: AppData, days: ClosedRange<DayNumber>? = nil, timeZone: TimeZone = .current
    ) async throws -> WorkoutHistory {
        let today = DayNumber(
            CalendarDay(epochSeconds: Int(data.now.timeIntervalSince1970), timeZone: timeZone))
        let first = try await data.database.firstWorkoutDay().map(DayNumber.init)
        // Tomorrow too: one recorded further east may already belong to it.
        let asked = days ?? min(first ?? today, today)...today + 1
        // A day more on both sides, for the other recording of a workout around midnight.
        let wider = CalendarDay(asked.lowerBound - 1)...CalendarDay(asked.upperBound + 1)
        let phone = try await data.database.phoneWorkouts(in: wider)
        return WorkoutHistory(
            phone: phone, strap: try await data.database.strapTrainings(in: wider), days: asked,
            estimates: try await data.database.estimatedCalories(of: phone))
    }

    subscript(id: WorkoutEntry.ID) -> WorkoutEntry? { entries.first { $0.id == id } }
}

/// Everything the screen of one saved workout shows.
struct WorkoutRecord: Sendable {
    /// Nil when nobody knows when the workout ended.
    let input: WorkoutInput?
    let figures: WorkoutFigures?

    var hasHeartRate: Bool { figures?.averageHeartRate != nil }

    static func load(
        _ entry: WorkoutEntry, from database: HelioDatabase, timeZone: TimeZone = .current
    ) async throws -> WorkoutRecord {
        if let phone = entry.phone {
            let input = WorkoutInput(
                phone, heartRate: try await database.phoneWorkoutHeartRate(startingAt: phone.workout.startTime))
            // The maximum of that moment, so the zones are the ones seen during the workout.
            var maximum = MaximumHeartRate(tested: phone.workout.maximumHeartRate)
            if maximum == nil { maximum = try await self.maximum(for: entry, from: database, timeZone) }
            return WorkoutRecord(input: input, figures: WorkoutFigures(input, maximum: maximum))
        }
        guard let training = entry.training else { return WorkoutRecord(input: nil, figures: nil) }
        let input = WorkoutInput(training, heartRate: try await database.heartRate(of: training))
        let maximum = try await maximum(for: entry, from: database, timeZone)
        return WorkoutRecord(input: input, figures: input.map { WorkoutFigures($0, maximum: maximum) })
    }

    private static func maximum(
        for entry: WorkoutEntry, from database: HelioDatabase, _ timeZone: TimeZone
    ) async throws -> MaximumHeartRate? {
        try await database.maximumHeartRate(on: CalendarDay(epochSeconds: entry.start, timeZone: timeZone))
    }
}
