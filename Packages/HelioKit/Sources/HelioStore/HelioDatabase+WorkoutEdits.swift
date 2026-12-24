import Foundation
import GRDB
import HelioProtocol

/// Names a saved workout by the start of its recording, which never changes.
public enum WorkoutReference: Hashable, Sendable {
    /// `PhoneWorkout.startTime`. What the strap recorded of the same workout follows the phone.
    case phone(Int)
    /// `WorkoutSummary.startTime` of every record of the training, so that it keeps its edits however the records
    /// are joined later.
    case strap([Int])

    fileprivate var isPhone: Bool {
        if case .phone = self { true } else { false }
    }

    fileprivate var starts: [Int] {
        switch self {
        case .phone(let start): [start]
        case .strap(let starts): starts
        }
    }
}

extension HelioDatabase {
    /// Says what a workout was. Every source keeps its own answer and the most certain one counts, so nothing here
    /// ever overrides the user, see `WorkoutKindLabel.best(_:)`. Nothing recorded and no result changes.
    ///
    /// - Parameters:
    ///   - kind: Nil with `.manual`: the user wants none. Nil with another source: it does not know, or not anymore.
    ///   - source: Not `.sport`, which is read from the record.
    /// - Returns: False when the workout is gone.
    @discardableResult
    public func setKind(
        _ kind: WorkoutKind?, source: WorkoutKindLabel.Source, of workout: WorkoutReference
    ) async throws -> Bool {
        precondition(source != .sport)
        return try await writer.write { db in
            let starts = try Self.stored(workout, in: db)
            for start in starts {
                if kind == nil, source != .manual {
                    try db.execute(
                        sql: "DELETE FROM workout_kind WHERE is_phone = ? AND start_time = ? AND source = ?",
                        arguments: [workout.isPhone, start, source.rawValue])
                } else {
                    try db.execute(
                        sql: """
                            INSERT OR REPLACE INTO workout_kind (is_phone, start_time, source, kind)
                            VALUES (?, ?, ?, ?)
                            """,
                        arguments: [workout.isPhone, start, source.rawValue, kind?.rawValue])
                }
            }
            return !starts.isEmpty
        }
    }

    /// Marks who the user trained with. Nothing recorded and no result changes.
    ///
    /// - Parameters:
    ///   - company: Nil takes the mark back.
    ///   - strap: `WorkoutSummary.startTime` of what the strap recorded of the same workout. The mark is kept once, at
    ///     `workout`, so theirs is removed.
    /// - Returns: False when the workout is gone.
    @discardableResult
    public func setCompany(
        _ company: WorkoutCompany?, of workout: WorkoutReference, alsoRecordedAt strap: [Int] = []
    ) async throws -> Bool {
        try await writer.write { db in
            let starts = try Self.stored(workout, in: db)
            guard !starts.isEmpty else { return false }
            for start in strap { try Self.removeCompany(ofStrapWorkoutAt: start, in: db) }
            for start in starts {
                if let company {
                    try db.execute(
                        sql: "INSERT OR REPLACE INTO workout_company (is_phone, start_time, company) VALUES (?, ?, ?)",
                        arguments: [workout.isPhone, start, company.rawValue])
                } else {
                    try db.execute(
                        sql: "DELETE FROM workout_company WHERE is_phone = ? AND start_time = ?",
                        arguments: [workout.isPhone, start])
                }
            }
            return true
        }
    }

    private static func removeCompany(ofStrapWorkoutAt start: Int, in db: Database) throws {
        try db.execute(sql: "DELETE FROM workout_company WHERE is_phone = 0 AND start_time = ?", arguments: [start])
    }

    /// Stored labels of a phone workout, also of one that is still being recorded.
    public func labels(ofPhoneWorkoutAt startTime: Int) async throws -> [WorkoutKindLabel] {
        try await writer.read { db in
            let labels = WorkoutEdits.labels(of: "phone_workout", isPhone: true)
            return try WorkoutEdits.labels(
                String.fetchOne(
                    db, sql: "SELECT \(labels) FROM phone_workout WHERE start_time = ?", arguments: [startTime]))
        }
    }

    /// Keeps only a part of a workout. The recording stays whole, so nil brings all of it back.
    ///
    /// - Returns: False when the workout is gone.
    @discardableResult
    public func setWindow(_ window: Range<Int>?, of workout: WorkoutReference) async throws -> Bool {
        try await writer.write { db in
            let starts = try Self.stored(workout, in: db)
            for start in starts {
                if let window {
                    try db.execute(
                        sql: """
                            INSERT OR REPLACE INTO workout_window (is_phone, start_time, window_start, window_end)
                            VALUES (?, ?, ?, ?)
                            """,
                        arguments: [workout.isPhone, start, window.lowerBound, window.upperBound])
                } else {
                    try db.execute(
                        sql: "DELETE FROM workout_window WHERE is_phone = ? AND start_time = ?",
                        arguments: [workout.isPhone, start])
                }
                try Self.removeResults(from: Self.day(ofRecordingAt: start, isPhone: workout.isPhone, in: db), in: db)
            }
            return !starts.isEmpty
        }
    }

    /// Deletes a workout for good, also when the strap sends it again.
    ///
    /// The phone's recording is removed. A record of the strap stays in the database as everyday movement, like the
    /// ones that never were a training.
    ///
    /// - Parameters:
    ///   - phone: `PhoneWorkout.startTime`. A record of the strap that mostly covers the same time and comes with a
    ///     later sync is deleted too.
    ///   - strap: `WorkoutSummary.startTime` of every record that belongs to the workout.
    public func deleteWorkout(phone: Int? = nil, strap: [Int] = []) async throws {
        try await writer.write { db in
            if let phone, let workout = try Self.phoneWorkout(startingAt: phone, in: db) {
                if let end = workout.endTime {
                    try Self.deleteStays(during: phone..<max(phone + 1, end), in: db)
                    try db.execute(
                        sql: "INSERT OR REPLACE INTO deleted_phone_workout (start_time, end_time) VALUES (?, ?)",
                        arguments: [phone, end])
                }
                try db.execute(sql: "DELETE FROM phone_workout WHERE start_time = ?", arguments: [phone])
                try Self.removeEdits(ofPhoneWorkoutAt: phone, in: db)
                try Self.removeResults(from: Self.day(of: workout), in: db)
            }
            for start in strap {
                let seconds = try Int.fetchOne(
                    db, sql: "SELECT total_seconds FROM workout WHERE start_time = ?", arguments: [start])
                try Self.deleteStays(during: start..<start + max(1, seconds ?? 1), in: db)
                try db.execute(
                    sql: "INSERT OR IGNORE INTO deleted_workout (start_time) VALUES (?)", arguments: [start])
                try Self.removeCompany(ofStrapWorkoutAt: start, in: db)
                try Self.removeResults(from: Self.day(ofRecordingAt: start, isPhone: false, in: db), in: db)
            }
        }
    }

    static func removeEdits(ofPhoneWorkoutAt start: Int, in db: Database) throws {
        for table in ["workout_kind", "workout_window", "workout_company"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE is_phone = 1 AND start_time = ?", arguments: [start])
        }
    }

    /// Deletes a record of the strap at least half of which is a phone workout the user has deleted. True when it
    /// was not deleted before.
    static func deleteWithPhoneWorkout(_ workout: StrapWorkout, in db: Database) throws -> Bool {
        let start = workout.summary.startTime
        // Without a known end it belongs where it started.
        return try deleteWithPhoneWorkout(startTime: start, endTime: max(start + 1, workout.endTime ?? start), in: db)
    }

    static func deleteWithPhoneWorkout(startTime start: Int, endTime end: Int, in db: Database) throws -> Bool {
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO deleted_workout (start_time)
                SELECT :start FROM deleted_phone_workout
                WHERE start_time < :end AND end_time > :start
                    AND 2 * (min(end_time, :end) - max(start_time, :start)) >= :end - :start
                LIMIT 1
                """,
            arguments: ["start": start, "end": end])
        return db.changesCount > 0
    }

    /// The recordings of `workout` that are in the database.
    private static func stored(_ workout: WorkoutReference, in db: Database) throws -> [Int] {
        let table = workout.isPhone ? "phone_workout" : "workout"
        return try workout.starts.filter { start in
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM \(table) WHERE start_time = ?)", arguments: [start]) ?? false
        }
    }

    private static func day(ofRecordingAt start: Int, isPhone: Bool, in db: Database) throws -> CalendarDay? {
        let table = isPhone ? "phone_workout" : "workout"
        return try Int.fetchOne(
            db, sql: "SELECT (start_time + utc_offset) / 86400 FROM \(table) WHERE start_time = ?", arguments: [start]
        ).map(CalendarDay.init(number:))
    }
}

/// Pieces of SQL for the tables next to a recording.
enum WorkoutEdits {
    /// A JSON array of [source, kind].
    static func labels(of table: String, isPhone: Bool) -> String {
        """
        (SELECT json_group_array(json_array(source, kind)) FROM workout_kind k
            WHERE k.is_phone = \(isPhone ? 1 : 0) AND k.start_time = \(table).start_time)
        """
    }

    static func labels(_ json: String?) throws -> [WorkoutKindLabel] {
        guard let json else { return [] }
        let pairs: [[String?]] = try JSON.decode(json)
        return pairs.compactMap { pair in
            guard let source = pair[0].flatMap(WorkoutKindLabel.Source.init) else { return nil }
            let kind = pair[1].flatMap(WorkoutKind.init)
            // A kind of a newer version is no answer, and not the same as none.
            return kind == nil && pair[1] != nil ? nil : WorkoutKindLabel(kind, source)
        }
    }

    /// Nil without a mark, and for one of a newer version.
    static func company(of table: String, isPhone: Bool) -> String {
        """
        (SELECT company FROM workout_company c
            WHERE c.is_phone = \(isPhone ? 1 : 0) AND c.start_time = \(table).start_time)
        """
    }

    static func company(_ row: Row) -> WorkoutCompany? {
        (row["company"] as String?).flatMap(WorkoutCompany.init)
    }

    /// Adds window_start and window_end.
    static func joinWindow(of table: String, isPhone: Bool) -> String {
        """
        LEFT JOIN workout_window w ON w.is_phone = \(isPhone ? 1 : 0) AND w.start_time = \(table).start_time
        """
    }

    static func window(_ row: Row) -> Range<Int>? {
        guard let start = row["window_start"] as Int?, let end = row["window_end"] as Int?, start < end else {
            return nil
        }
        return start..<end
    }
}
