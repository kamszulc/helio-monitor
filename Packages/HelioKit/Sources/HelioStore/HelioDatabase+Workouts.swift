import Foundation
import GRDB
import HelioProtocol

/// A workout of the strap for a list, with what the strap said about it in other history types. Its heart rate is in
/// `HelioDatabase.workoutDetail(startingAt:)`.
public struct StoredWorkout: Equatable, Sendable {
    public let summary: WorkoutSummary
    /// UTC epoch seconds.
    public let endTime: Int?
    public let hasDetail: Bool
    public let effect: WorkoutEffect?
    public let recovery: WorkoutRecovery?
    /// The user deleted it. The record stays, because the strap's effects are told apart by it, but it is no workout.
    public internal(set) var isDeleted = false
    /// Stored ones, at most one of a source.
    public internal(set) var labels: [WorkoutKindLabel] = []
    /// The part the user kept, always within the record. Nil: all of it.
    public internal(set) var window: Range<Int>?
    /// Nil: the user did not mark it.
    public internal(set) var company: WorkoutCompany?
    /// Not from the strap but from another app's export. Its heart rate is only in the activity minutes, and the
    /// average and maximum in `summary` are worked out from them.
    public internal(set) var isImported = false
    /// Only for imported ones.
    public internal(set) var distanceMetres: Double?
}

extension StoredWorkout {
    /// What it was, also by the sport of the strap. Nil: nobody knows.
    public var kind: WorkoutKindLabel? {
        .best(labels + [WorkoutKindLabel(sport: summary.sportType)].compactMap(\.self))
    }

    /// Set when the user said what it was, also that it has no kind.
    public var manualLabel: WorkoutKindLabel? { labels.first { $0.source == .manual } }
}

/// A workout whose detail could not be fetched yet.
public struct MissingWorkoutDetail: Equatable, Sendable {
    public let workoutStartTime: Int
    public let totalSeconds: Int?
    /// The cursor to ask for type 6 with.
    public let cursor: Int
}

extension HelioDatabase {
    /// How long after the known end of a workout its effect may be dated: the end is a guess without the detail.
    static let effectTolerance = 3600

    private static let effectColumns = [
        "user_max_heart_rate", "epoc", "vo2_max", "aerobic_effect", "anaerobic_effect", "recovery_minutes",
        "weekly_load", "monthly_load", "optimal_load_low", "optimal_load_high", "last_valid_vo2_max",
    ]

    /// Stores a workout and the cursor after it. Call it from `HistoryClient.fetchWorkouts(onWorkout:)`, for a
    /// failure too: then only the cursor moves.
    ///
    /// A detail that is already stored stays when the strap no longer has it.
    public func save(_ result: Result<StrapWorkout, WorkoutParseError>, nextCursor: Int) async throws {
        try await writer.write { db in
            if case .success(let workout) = result { try Self.save(workout, in: db) }
            try Self.moveCursor(of: .workoutSummary, to: nextCursor, in: db)
        }
    }

    /// The answer to a `MissingWorkoutDetail`. Nil: the strap has none, so it will not be asked for again.
    public func saveDetail(_ detail: WorkoutDetail?, ofWorkoutStartingAt startTime: Int) async throws {
        try await writer.write { db in
            guard let stored = try Self.workout(startingAt: startTime, in: db) else { return }
            try Self.save(StrapWorkout(summary: stored.summary, detail: detail, detailRetryCursor: nil), in: db)
        }
    }

    public func missingWorkoutDetails() async throws -> [MissingWorkoutDetail] {
        try await writer.read { db in
            let sql = """
                SELECT start_time, total_seconds, detail_retry_cursor FROM workout
                WHERE detail_retry_cursor IS NOT NULL ORDER BY start_time
                """
            return try Row.fetchAll(db, sql: sql).map {
                MissingWorkoutDetail(workoutStartTime: $0[0], totalSeconds: $0[1], cursor: $0[2])
            }
        }
    }

    /// Type 59.
    public func save(_ effect: WorkoutEffect, nextCursor: Int, timeZone: TimeZone = .current) async throws {
        try await writer.write { db in
            let load = effect.optimalTrainingLoad
            let changes = db.totalChangesCount
            try db.execute(
                sql: """
                    INSERT INTO workout_effect (end_time, \(Self.effectColumns.joined(separator: ", ")))
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    \(SQL.replaceWhenDifferent(key: "end_time", Self.effectColumns))
                    """,
                arguments: [
                    effect.endTime, effect.userMaximumHeartRate, effect.epoc, effect.vo2Max,
                    effect.aerobicTrainingEffect, effect.anaerobicTrainingEffect, effect.recoveryMinutes,
                    effect.weeklyTrainingLoad, effect.monthlyTrainingLoad, load?.lowerBound, load?.upperBound,
                    effect.lastValidVO2Max,
                ])
            if db.totalChangesCount != changes {
                let day = CalendarDay(epochSeconds: effect.endTime, timeZone: timeZone)
                try Self.removeResults(from: day, in: db)
            }
            try Self.moveCursor(of: .workoutEffect, to: nextCursor, in: db)
        }
    }

    /// Type 70.
    public func save(
        _ recoveries: [WorkoutRecovery], nextCursor: Int, timeZone: TimeZone = .current
    ) async throws {
        try await writer.write { db in
            for recovery in recoveries {
                let changes = db.totalChangesCount
                try db.execute(
                    sql: """
                        INSERT INTO workout_recovery (workout_start, heart_rate) VALUES (?, ?)
                        \(SQL.replaceWhenDifferent(key: "workout_start", ["heart_rate"]))
                        """,
                    arguments: [recovery.workoutStartTime, JSON.encode(recovery.heartRate)])
                guard db.totalChangesCount != changes else { continue }
                let day = CalendarDay(epochSeconds: recovery.workoutStartTime, timeZone: timeZone)
                try Self.removeResults(from: day, in: db)
            }
            try Self.moveCursor(of: .recoveryHeartRate, to: nextCursor, in: db)
        }
    }

    /// Workouts that started on these local days, oldest first.
    public func workouts(in days: ClosedRange<CalendarDay>) async throws -> [StoredWorkout] {
        try await writer.read { db in try Self.workouts(in: days, db) }
    }

    /// Local day of the oldest workout that was not deleted, from either device. Nil: there is none.
    public func firstWorkoutDay() async throws -> CalendarDay? {
        try await writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT min(day) FROM (
                        SELECT (start_time + utc_offset) / 86400 AS day FROM workout
                        WHERE start_time NOT IN (SELECT start_time FROM deleted_workout)
                        UNION ALL
                        SELECT (start_time + utc_offset) / 86400 FROM phone_workout WHERE end_time IS NOT NULL)
                    """
            ).map(CalendarDay.init(number:))
        }
    }

    static func workouts(in days: ClosedRange<CalendarDay>, _ db: Database) throws -> [StoredWorkout] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT workout.*, (SELECT time_ms FROM workout_heart_rate WHERE workout_start = workout.start_time
                    ORDER BY position DESC LIMIT 1) AS last_time_ms,
                    EXISTS (SELECT 1 FROM deleted_workout d WHERE d.start_time = workout.start_time) AS is_deleted,
                    \(WorkoutEdits.labels(of: "workout", isPhone: false)) AS labels, window_start, window_end,
                    \(WorkoutEdits.company(of: "workout", isPhone: false)) AS company,
                    \(Self.importedHeartRate("avg")) AS imported_average, \(Self.importedHeartRate("max")) AS imported_maximum
                FROM workout \(WorkoutEdits.joinWindow(of: "workout", isPhone: false))
                WHERE (workout.start_time + utc_offset) / 86400 BETWEEN ? AND ? ORDER BY workout.start_time
                """,
            arguments: [days.lowerBound.number, days.upperBound.number])
        return try rows.map { row in
            let summary = Self.summary(row)
            // Nothing the strap says belongs to a workout it did not record.
            if row["is_imported"] {
                return StoredWorkout(
                    summary: summary, endTime: summary.totalSeconds.map { summary.startTime + $0 }, hasDetail: false,
                    effect: nil, recovery: nil, isDeleted: row["is_deleted"],
                    labels: try WorkoutEdits.labels(row["labels"]), window: WorkoutEdits.window(row),
                    company: WorkoutEdits.company(row), isImported: true, distanceMetres: row["distance_m"])
            }
            let last = (row["last_time_ms"] as Int?).map { WorkoutDetail.HeartRate(time: $0, bpm: 0) }
            // The end depends on nothing but the last reading.
            let end =
                StrapWorkout(
                    summary: summary, detail: last.map { WorkoutDetail(heartRate: [$0], events: []) },
                    detailRetryCursor: nil
                ).endTime
            let effect = try Self.effect(of: summary.startTime, endTime: end, in: db)
            let recovery = try String.fetchOne(
                db, sql: "SELECT heart_rate FROM workout_recovery WHERE workout_start = ?",
                arguments: [summary.startTime])
            return StoredWorkout(
                summary: summary, endTime: effect?.endTime ?? end, hasDetail: row["events"] != nil,
                effect: effect,
                recovery: try recovery.map {
                    WorkoutRecovery(workoutStartTime: summary.startTime, heartRate: try JSON.decode($0))
                },
                isDeleted: row["is_deleted"], labels: try WorkoutEdits.labels(row["labels"]),
                window: WorkoutEdits.window(row), company: WorkoutEdits.company(row))
        }
    }

    /// NULL for a workout of the strap, and when nothing was measured.
    private static func importedHeartRate(_ function: String) -> String {
        """
        iif(is_imported, (SELECT round(\(function)(heart_rate)) FROM activity_minute m
            WHERE m.time > workout.start_time - 60 AND m.time < workout.start_time + total_seconds), NULL)
        """
    }

    public func workoutDetail(startingAt startTime: Int) async throws -> WorkoutDetail? {
        try await writer.read { db in try Self.workout(startingAt: startTime, in: db)?.detail }
    }

    // MARK: - One workout

    private static func save(_ new: StrapWorkout, in db: Database) throws {
        let summary = new.summary
        try replaceImport(with: new, in: db)
        let stored = try workout(startingAt: summary.startTime, in: db)
        let detail = new.detail ?? stored?.detail
        let workout = StrapWorkout(
            summary: summary, detail: detail, detailRetryCursor: detail == nil ? new.detailRetryCursor : nil)
        let day = CalendarDay(number: (summary.startTime + summary.utcOffset) / 86_400)
        if try deleteWithPhoneWorkout(workout, in: db) { try removeResults(from: day, in: db) }
        guard workout != stored else { return }

        try db.execute(sql: "DELETE FROM workout WHERE start_time = ?", arguments: [summary.startTime])
        try db.execute(
            sql: """
                INSERT INTO workout (start_time, utc_offset, sport_type, sport_subtype, total_seconds,
                    exercise_seconds, calories, average_heart_rate, maximum_heart_rate, minimum_heart_rate,
                    aerobic_effect, anaerobic_effect, training_load, vo2_max, steps, events, detail_retry_cursor)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                summary.startTime, summary.utcOffset, summary.sportType, summary.sportSubtype, summary.totalSeconds,
                summary.exerciseSeconds, summary.calories, summary.averageHeartRate, summary.maximumHeartRate,
                summary.minimumHeartRate, summary.aerobicTrainingEffect, summary.anaerobicTrainingEffect,
                summary.trainingLoad, summary.vo2Max, summary.steps,
                workout.detail.map { JSON.encode($0.events.map { [$0.time, $0.code] }) }, workout.detailRetryCursor,
            ])
        let insert = try db.cachedStatement(
            sql: "INSERT INTO workout_heart_rate (workout_start, position, time_ms, bpm) VALUES (?, ?, ?, ?)")
        for (position, reading) in (workout.detail?.heartRate ?? []).enumerated() {
            try insert.execute(arguments: [summary.startTime, position, reading.time, reading.bpm])
        }
        try removeResults(from: day, in: db)
    }

    static func workout(startingAt startTime: Int, in db: Database) throws -> StrapWorkout? {
        guard
            let row = try Row.fetchOne(db, sql: "SELECT * FROM workout WHERE start_time = ?", arguments: [startTime])
        else { return nil }
        var detail: WorkoutDetail?
        if let events = row["events"] as String? {
            let pairs: [[Int]] = try JSON.decode(events)
            let heartRate = try Row.fetchAll(
                db, sql: "SELECT time_ms, bpm FROM workout_heart_rate WHERE workout_start = ? ORDER BY position",
                arguments: [startTime])
            detail = WorkoutDetail(
                heartRate: heartRate.map { WorkoutDetail.HeartRate(time: $0[0], bpm: $0[1]) },
                events: pairs.map { WorkoutDetail.Event(time: $0[0], code: $0[1]) })
        }
        return StrapWorkout(summary: summary(row), detail: detail, detailRetryCursor: row["detail_retry_cursor"])
    }

    private static func summary(_ row: Row) -> WorkoutSummary {
        WorkoutSummary(
            startTime: row["start_time"], utcOffset: row["utc_offset"], sportType: row["sport_type"],
            sportSubtype: row["sport_subtype"], totalSeconds: row["total_seconds"],
            exerciseSeconds: row["exercise_seconds"], calories: row["calories"],
            averageHeartRate: row["average_heart_rate"] ?? (row["imported_average"] as Double?).map { Int($0) },
            maximumHeartRate: row["maximum_heart_rate"] ?? (row["imported_maximum"] as Double?).map { Int($0) },
            minimumHeartRate: row["minimum_heart_rate"], aerobicTrainingEffect: row["aerobic_effect"],
            anaerobicTrainingEffect: row["anaerobic_effect"], trainingLoad: row["training_load"],
            vo2Max: row["vo2_max"], steps: row["steps"])
    }

    /// An effect has only its end, so it belongs to the last workout that started before it.
    private static func effect(of startTime: Int, endTime: Int?, in db: Database) throws -> WorkoutEffect? {
        let end = endTime ?? startTime
        let row = try Row.fetchOne(
            db,
            sql: """
                SELECT * FROM workout_effect
                WHERE end_time > :start AND end_time <= :latest
                    AND end_time <= coalesce((SELECT min(start_time) FROM workout WHERE start_time > :start), :latest)
                ORDER BY abs(end_time - :end) LIMIT 1
                """,
            arguments: ["start": startTime, "latest": end + effectTolerance, "end": end])
        return row.map { row in
            let low: Int? = row["optimal_load_low"]
            let high: Int? = row["optimal_load_high"]
            return WorkoutEffect(
                endTime: row["end_time"], userMaximumHeartRate: row["user_max_heart_rate"], epoc: row["epoc"],
                vo2Max: row["vo2_max"], aerobicTrainingEffect: row["aerobic_effect"],
                anaerobicTrainingEffect: row["anaerobic_effect"], recoveryMinutes: row["recovery_minutes"],
                weeklyTrainingLoad: row["weekly_load"], monthlyTrainingLoad: row["monthly_load"],
                optimalTrainingLoad: low.flatMap { low in high.map { low...$0 } },
                lastValidVO2Max: row["last_valid_vo2_max"])
        }
    }
}
