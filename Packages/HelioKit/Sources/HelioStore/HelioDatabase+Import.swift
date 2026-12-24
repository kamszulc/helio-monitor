import Foundation
import GRDB
import HelioProtocol

/// A workout from another app's export.
public struct ImportedWorkout: Equatable, Sendable {
    /// UTC epoch seconds.
    public let startTime: Int
    public let utcOffset: Int
    /// Of `WorkoutSport`.
    public let sport: Int
    public let seconds: Int
    public let calories: Int?
    public let distanceMetres: Double?

    public init(
        startTime: Int, utcOffset: Int, sport: Int, seconds: Int, calories: Int? = nil, distanceMetres: Double? = nil
    ) {
        self.startTime = startTime
        self.utcOffset = utcOffset
        self.sport = sport
        self.seconds = seconds
        self.calories = calories
        self.distanceMetres = distanceMetres
    }

    fileprivate var day: CalendarDay { CalendarDay(number: (startTime + utcOffset) / 86_400) }
}

/// Heart rate and steps of one minute from another app's export.
public struct ImportedMinute: Equatable, Sendable {
    /// UTC epoch seconds of its beginning.
    public let time: Int
    public let utcOffset: Int
    public let heartRate: Int?
    public let steps: Int?

    public init(time: Int, utcOffset: Int, heartRate: Int?, steps: Int?) {
        self.time = time
        self.utcOffset = utcOffset
        self.heartRate = heartRate
        self.steps = steps
    }
}

/// What another app exported, understood and ready to be saved.
public struct ImportedHistory: Equatable, Sendable {
    public var workouts: [ImportedWorkout]
    public var nights: [SleepRecord]
    public var minutes: [ImportedMinute]
    /// Of the whole day.
    public var dailySteps: [CalendarDay: Int]

    public init(
        workouts: [ImportedWorkout] = [], nights: [SleepRecord] = [], minutes: [ImportedMinute] = [],
        dailySteps: [CalendarDay: Int] = [:]
    ) {
        self.workouts = workouts
        self.nights = nights
        self.minutes = minutes
        self.dailySteps = dailySteps
    }

    public var isEmpty: Bool { workouts.isEmpty && nights.isEmpty && minutes.isEmpty && dailySteps.isEmpty }

    /// Local days with a heart rate or steps.
    public var measuredDays: Set<CalendarDay> {
        Set(Set(minutes.map { ($0.time + $0.utcOffset) / 86_400 }).map(CalendarDay.init(number:)))
            .union(dailySteps.keys)
    }

    /// From the first to the last local day with anything. Nil when empty.
    public var days: ClosedRange<CalendarDay>? {
        let days = measuredDays.union(workouts.map(\.day)).union(nights.map(\.day))
        return days.min().flatMap { first in days.max().map { first...$0 } }
    }
}

/// What an import does to the database, or would do.
public struct ImportOutcome: Equatable, Sendable {
    public struct Count: Equatable, Sendable {
        /// Not in the database before.
        public internal(set) var new = 0
        /// Already there from an earlier import.
        public internal(set) var imported = 0
        /// The strap or the phone recorded the same.
        public internal(set) var recorded = 0

        public init(new: Int = 0, imported: Int = 0, recorded: Int = 0) {
            self.new = new
            self.imported = imported
            self.recorded = recorded
        }
    }

    public internal(set) var workouts = Count()
    /// Of `workouts`, the ones the user deleted before. They stay deleted.
    public internal(set) var deletedWorkouts = 0
    public internal(set) var nights = Count()
    /// Days with a heart rate or steps. A day the strap recorded in part and the import filled up is new.
    public internal(set) var days = Count()

    /// Something was added or filled up, also on days that were there before.
    public internal(set) var hasChanges = false

    public init() {}
}

/// What is in the database from imports.
public struct ImportedTotals: Equatable, Sendable {
    /// Also those the app does not list, without the deleted ones.
    public let workouts: Int
    public let nights: Int
    /// Days with a heart rate or steps.
    public let days: Int
    public let range: ClosedRange<CalendarDay>
}

extension HelioDatabase {
    /// Adds what another app exported. What the strap and the phone recorded always stays as it is, and a workout one
    /// of them recorded is left out, so the same import again changes nothing. A cancelled one leaves no trace.
    ///
    /// - Parameter timeZone: The one the export was read with.
    ///
    /// Call `updateDailyResults` and `updateKinds` afterwards.
    @discardableResult
    public func save(_ history: ImportedHistory, timeZone: TimeZone = .current) async throws -> ImportOutcome {
        try await writer.write { db in try Self.save(history, timeZone, in: db) }
    }

    /// What `save(_:)` would do. It is tried and taken back, so the two always agree.
    public func preview(_ history: ImportedHistory, timeZone: TimeZone = .current) async throws -> ImportOutcome {
        try await writer.writeWithoutTransaction { db in
            var outcome = ImportOutcome()
            try db.inTransaction {
                outcome = try Self.save(history, timeZone, in: db)
                return .rollback
            }
            return outcome
        }
    }

    /// Nil without anything imported.
    public func importedTotals() async throws -> ImportedTotals? {
        try await writer.read { db in
            let workouts = try Int.fetchAll(
                db,
                sql: """
                    SELECT (start_time + utc_offset) / 86400 FROM workout
                    WHERE is_imported = 1 AND start_time NOT IN (SELECT start_time FROM deleted_workout)
                    """)
            let nights = try Self.importedNights(in: db)
            let days = try Self.importedDays(in: db)
            let all = days.union(nights).union(workouts.map(CalendarDay.init(number:)))
            guard let first = all.min(), let last = all.max() else { return nil }
            return ImportedTotals(
                workouts: workouts.count, nights: nights.count, days: days.count, range: first...last)
        }
    }

    /// Removes everything imported, and nothing else. What the user said about imported workouts, also that they are
    /// deleted, is remembered for the next import.
    public func removeImport() async throws {
        try await writer.write { db in
            let nights = try Self.importedNights(in: db)
            let days = try Self.importedDays(in: db)
            let workout = try Int.fetchOne(
                db, sql: "SELECT min((start_time + utc_offset) / 86400) FROM workout WHERE is_imported = 1"
            ).map(CalendarDay.init(number:))
            try db.execute(
                sql: """
                    DELETE FROM workout_kind WHERE is_phone = 0 AND source NOT IN (\(Self.lastingSources))
                        AND start_time IN (SELECT start_time FROM workout WHERE is_imported = 1)
                    """)
            for table in ["workout", "activity_minute", "sleep_day"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE is_imported = 1")
            }
            try db.execute(sql: "DELETE FROM imported_day")
            try Self.removeResults(from: [nights.min(), days.min(), workout].compactMap(\.self).min(), in: db)
        }
    }

    /// Nights that come from an import.
    public func importedNights() async throws -> Set<CalendarDay> {
        try await writer.read { db in try Self.importedNights(in: db) }
    }

    /// Steps of whole days as another app counted them.
    public func importedSteps(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: Int] {
        try await writer.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT day, steps FROM imported_day WHERE day BETWEEN ? AND ?",
                arguments: [days.lowerBound.description, days.upperBound.description])
            return Dictionary(
                uniqueKeysWithValues: rows.compactMap { row in CalendarDay(row[0]).map { ($0, row[1]) } })
        }
    }

    /// Number of imported minutes with a heart rate on each day that has any imported minute.
    public func importedHeartRateMinutes(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: Int] {
        try await writer.read { db in try Self.importedHeartRateMinutes(in: days, db) }
    }

    static func importedHeartRateMinutes(
        in days: ClosedRange<CalendarDay>, _ db: Database
    ) throws -> [CalendarDay: Int] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT (time + utc_offset) / 86400 AS day_number, count(heart_rate) FROM activity_minute
                WHERE is_imported = 1 AND \(LocalDays.condition) GROUP BY day_number
                """, arguments: LocalDays.arguments(days))
        return Dictionary(uniqueKeysWithValues: rows.map { (CalendarDay(number: $0[0]), $0[1]) })
    }

    private static func importedNights(in db: Database) throws -> Set<CalendarDay> {
        Set(
            try String.fetchAll(db, sql: "SELECT day FROM sleep_day WHERE is_imported = 1")
                .compactMap { CalendarDay($0) })
    }

    private static func importedDays(in db: Database) throws -> Set<CalendarDay> {
        let minutes = try Int.fetchAll(
            db, sql: "SELECT DISTINCT (time + utc_offset) / 86400 FROM activity_minute WHERE is_imported = 1")
        let steps = try String.fetchAll(db, sql: "SELECT day FROM imported_day").compactMap { CalendarDay($0) }
        return Set(minutes.map(CalendarDay.init(number:))).union(steps)
    }

    // MARK: - Saving

    private static func save(
        _ history: ImportedHistory, _ timeZone: TimeZone, in db: Database
    ) throws -> ImportOutcome {
        var outcome = ImportOutcome()
        var changed: [CalendarDay] = []
        for workout in history.workouts.sorted(by: { $0.startTime < $1.startTime }) {
            if try save(workout, &outcome, in: db) { changed.append(workout.day) }
        }
        for night in history.nights where try save(night, timeZone, &outcome, in: db) { changed.append(night.day) }
        changed += try saveDays(history, &outcome, in: db)
        try removeResults(from: changed.min(), in: db)
        outcome.hasChanges = !changed.isEmpty
        return outcome
    }

    /// True when anything changed.
    private static func save(
        _ workout: ImportedWorkout, _ outcome: inout ImportOutcome, in db: Database
    ) throws -> Bool {
        let time = workout.startTime..<workout.startTime + max(1, workout.seconds)
        let phone = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (SELECT 1 FROM phone_workout WHERE start_time < :end AND end_time > :start
                    AND \(SameTime.condition("start_time", "end_time")))
                """,
            arguments: SameTime.arguments(time))
        let isCovered = try isCoveredByStrap(time, in: db)
        let others = try strapWorkouts(at: time, in: db).filter {
            $0.isImported ? $0.start != time.lowerBound : isCovered || $0.start == time.lowerBound
        }
        guard phone != true, others.isEmpty else {
            if phone != true, others.allSatisfy(\.isImported) {
                outcome.workouts.imported += 1
            } else {
                outcome.workouts.recorded += 1
            }
            return false
        }
        let isKnown = try exists("workout WHERE start_time = ?", [workout.startTime], in: db)
        let changes = db.totalChangesCount
        let columns = ["utc_offset", "sport_type", "total_seconds", "calories", "distance_m"]
        try db.execute(
            sql: """
                INSERT INTO workout (start_time, \(columns.joined(separator: ", ")), is_imported)
                VALUES (?, ?, ?, ?, ?, ?, 1) \(SQL.replaceWhenDifferent(key: "start_time", columns))
                """,
            arguments: [
                workout.startTime, workout.utcOffset, workout.sport, workout.seconds, workout.calories,
                workout.distanceMetres,
            ])
        let isChanged = db.totalChangesCount != changes
        // One the user deleted from the phone does not come back this way either.
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO deleted_workout (start_time) SELECT :start FROM deleted_phone_workout
                WHERE start_time < :end AND end_time > :start AND \(SameTime.condition("start_time", "end_time")) LIMIT 1
                """,
            arguments: SameTime.arguments(time))
        if try exists("deleted_workout WHERE start_time = ?", [workout.startTime], in: db) {
            outcome.deletedWorkouts += 1
        } else if isKnown {
            outcome.workouts.imported += 1
        } else {
            outcome.workouts.new += 1
        }
        return isChanged
    }

    private static func save(
        _ night: SleepRecord, _ timeZone: TimeZone, _ outcome: inout ImportOutcome, in db: Database
    ) throws -> Bool {
        let day = night.day
        let isImported = try Bool.fetchOne(
            db, sql: "SELECT is_imported FROM sleep_day WHERE day = ?", arguments: [day.description])
        if isImported == false {
            outcome.nights.recorded += 1
            return false
        }
        if isImported == nil { outcome.nights.new += 1 } else { outcome.nights.imported += 1 }
        if isImported == true, try sleep(in: day...day, db).first == night { return false }
        try insert(night, timeZone: timeZone, isImported: true, in: db)
        return true
    }

    /// Returns the days that changed.
    private static func saveDays(
        _ history: ImportedHistory, _ outcome: inout ImportOutcome, in db: Database
    ) throws -> [CalendarDay] {
        // What the strap measured in the same minute stays. A file with only the steps keeps the heart rate of another.
        let upsert = try db.cachedStatement(
            sql: """
                INSERT INTO activity_minute (time, utc_offset, raw_mode, steps, heart_rate, raw_sleep, is_imported)
                VALUES (?, ?, \(unknownMode), ?, ?, x'', 1)
                ON CONFLICT (time) DO UPDATE SET steps = coalesce(excluded.steps, steps),
                    heart_rate = coalesce(excluded.heart_rate, heart_rate), utc_offset = excluded.utc_offset
                WHERE is_imported = 1 AND (steps, heart_rate, utc_offset) IS NOT
                    (coalesce(excluded.steps, steps), coalesce(excluded.heart_rate, heart_rate), excluded.utc_offset)
                """)
        var before = try importedDays(in: db)
        var changed: Set<CalendarDay> = []
        for minute in history.minutes {
            let changes = db.totalChangesCount
            try upsert.execute(arguments: [minute.time, minute.utcOffset, minute.steps, minute.heartRate])
            if db.totalChangesCount != changes {
                changed.insert(CalendarDay(number: (minute.time + minute.utcOffset) / 86_400))
            }
        }
        // The strap counted this whole day itself.
        let full = 1380
        for (day, steps) in history.dailySteps {
            let recorded =
                try Int.fetchOne(
                    db,
                    sql: "SELECT count(steps) FROM activity_minute WHERE is_imported = 0 AND \(LocalDays.condition)",
                    arguments: LocalDays.arguments(day...day)) ?? 0
            if recorded >= full { continue }
            let changes = db.totalChangesCount
            try db.execute(
                sql: """
                    INSERT INTO imported_day (day, steps) VALUES (?, ?) \(SQL.replaceWhenDifferent(key: "day", ["steps"]))
                    """, arguments: [day.description, steps])
            if db.totalChangesCount != changes { changed.insert(day) }
        }
        let after = try importedDays(in: db)
        for day in history.measuredDays {
            if before.remove(day) != nil {
                outcome.days.imported += 1
            } else if after.contains(day) {
                outcome.days.new += 1
            } else {
                outcome.days.recorded += 1
            }
        }
        return Array(changed)
    }

    /// `ActivityMinute.kind` is nil for it: an export does not say what kind of minute it was.
    private static let unknownMode = 0x0F

    private static func exists(_ rest: String, _ arguments: StatementArguments, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM \(rest))", arguments: arguments) ?? false
    }

    // MARK: - The strap brings the same workout later

    private static func strapWorkouts(
        at time: Range<Int>, in db: Database
    ) throws -> [(start: Int, end: Int, isImported: Bool)] {
        let end = "start_time + max(1, ifnull(total_seconds, 1))"
        return try Row.fetchAll(
            db,
            sql: """
                SELECT start_time, \(end), is_imported FROM workout
                WHERE start_time > :start - 172800 AND start_time < :end AND \(end) > :start
                    AND \(SameTime.condition("start_time", end)) ORDER BY start_time
                """,
            arguments: SameTime.arguments(time)
        ).map { ($0[0], $0[1], $0[2]) }
    }

    /// Whether the strap's records cover at least half of an imported workout. A few minutes it noticed by itself do not
    /// stand for a long workout.
    ///
    /// - Parameter new: A record that is not stored yet.
    private static func isCoveredByStrap(
        _ imported: Range<Int>, with new: Range<Int>? = nil, in db: Database
    ) throws -> Bool {
        let end = "start_time + max(1, ifnull(total_seconds, 1))"
        let stored =
            try Int.fetchOne(
                db,
                sql: """
                    SELECT sum(min(\(end), :end) - max(start_time, :start)) FROM workout
                    WHERE is_imported = 0 AND start_time > :start - 172800 AND start_time < :end AND \(end) > :start
                        AND start_time IS NOT :new
                    """,
                arguments: ["start": imported.lowerBound, "end": imported.upperBound, "new": new?.lowerBound]) ?? 0
        return 2 * (stored + (new?.clamped(to: imported).count ?? 0)) >= imported.count
    }

    /// What nothing can work out again, for SQL.
    private static let lastingSources = [WorkoutKindLabel.Source.manual, .hourBeforeRules]
        .map { "'\($0.rawValue)'" }.joined(separator: ", ")

    /// Removes imported records of a workout the strap has now sent itself. What the user said about them goes over to
    /// the strap's record.
    static func replaceImport(with workout: StrapWorkout, in db: Database) throws {
        let start = workout.summary.startTime
        let time = start..<start + max(1, workout.summary.totalSeconds ?? 1)
        for imported in try strapWorkouts(at: time, in: db) where imported.isImported {
            let old = imported.start
            // One with the same start cannot stay: the start names a record.
            let covered = old..<max(old + 1, imported.end)
            guard try old == start || isCoveredByStrap(covered, with: time, in: db) else { continue }
            if old != start {
                let keys: StatementArguments = [start, old]
                for table in ["workout_kind", "workout_company", "workout_window"] {
                    // A window counts only within the recording.
                    let limit =
                        switch table {
                        case "workout_window":
                            " AND window_start >= \(time.lowerBound) AND window_end <= \(time.upperBound)"
                        case "workout_kind": " AND source IN (\(lastingSources))"
                        default: ""
                        }
                    try db.execute(
                        sql:
                            "UPDATE OR IGNORE \(table) SET start_time = ? WHERE is_phone = 0 AND start_time = ?\(limit)",
                        arguments: keys)
                    try db.execute(
                        sql: "DELETE FROM \(table) WHERE is_phone = 0 AND start_time = ?", arguments: [old])
                }
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO deleted_workout (start_time)
                        SELECT ? FROM deleted_workout WHERE start_time = ?
                        """, arguments: keys)
            }
            let offset = try Int.fetchOne(
                db, sql: "SELECT utc_offset FROM workout WHERE start_time = ?", arguments: [old])
            try db.execute(sql: "DELETE FROM workout WHERE start_time = ?", arguments: [old])
            try removeResults(from: CalendarDay(number: (old + (offset ?? 0)) / 86_400), in: db)
        }
    }
}

/// Two recordings are one workout when they share at least half of the shorter one, as on the list.
private enum SameTime {
    static func condition(_ start: String, _ end: String) -> String {
        "2 * (min(\(end), :end) - max(\(start), :start)) >= min(\(end) - \(start), :end - :start)"
    }

    static func arguments(_ time: Range<Int>) -> StatementArguments {
        ["start": time.lowerBound, "end": time.upperBound]
    }
}
