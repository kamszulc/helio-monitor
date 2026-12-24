import Foundation
import GRDB
import HelioProtocol

/// A workout recorded by the phone from the live heart rate. Times are UTC epoch seconds.
public struct PhoneWorkout: Equatable, Sendable {
    public struct HeartRate: Equatable, Sendable {
        public let time: Int
        public let bpm: Int

        public init(time: Int, bpm: Int) {
            self.time = time
            self.bpm = bpm
        }
    }

    /// Identifies the workout.
    public let startTime: Int
    /// Seconds east of UTC at the start.
    public let utcOffset: Int
    /// The maximum the zones were counted with, so the saved zones stay the ones seen live. Nil: not known then.
    public let maximumHeartRate: Int?
    /// Nil while it is being recorded, also when the app was ended in the middle.
    public var endTime: Int?
    public var pauses: [Range<Int>]
    /// Set while the workout is paused.
    public var pausedSince: Int?
    /// Percent of the strap's battery at both ends.
    public var batteryAtStart: Int?
    public var batteryAtEnd: Int?

    public init(
        startTime: Int, utcOffset: Int, maximumHeartRate: Int?, endTime: Int? = nil, pauses: [Range<Int>] = [],
        pausedSince: Int? = nil, batteryAtStart: Int? = nil, batteryAtEnd: Int? = nil
    ) {
        self.startTime = startTime
        self.utcOffset = utcOffset
        self.maximumHeartRate = maximumHeartRate
        self.endTime = endTime
        self.pauses = pauses
        self.pausedSince = pausedSince
        self.batteryAtStart = batteryAtStart
        self.batteryAtEnd = batteryAtEnd
    }
}

/// A finished workout for a list, without its readings.
public struct StoredPhoneWorkout: Equatable, Sendable {
    public let workout: PhoneWorkout
    /// Of the recording.
    public let endTime: Int
    /// Between `start` and `end`. Nil without any reading.
    public let averageHeartRate: Double?
    /// Stored ones, at most one of a source.
    public internal(set) var labels: [WorkoutKindLabel] = []
    /// The part the user kept, always within the recording. Nil: all of it.
    public internal(set) var window: Range<Int>?
    /// Nil: the user did not mark it.
    public internal(set) var company: WorkoutCompany?

    public var start: Int { window?.lowerBound ?? workout.startTime }
    public var end: Int { window?.upperBound ?? endTime }
}

extension HelioDatabase {
    /// Call it before the first reading, so that nothing is lost when the app is ended.
    public func startPhoneWorkout(_ workout: PhoneWorkout) async throws {
        try await writer.write { db in
            try db.execute(
                sql: "INSERT INTO phone_workout (start_time, utc_offset, max_heart_rate) VALUES (?, ?, ?)",
                arguments: [workout.startTime, workout.utcOffset, workout.maximumHeartRate])
            _ = try Self.update(workout, in: db)
        }
    }

    /// Everything but the readings. False when the workout is gone, for example because all data was deleted.
    @discardableResult
    public func updatePhoneWorkout(_ workout: PhoneWorkout) async throws -> Bool {
        try await writer.write { db in try Self.update(workout, in: db) }
    }

    /// Readings already stored stay as they are. False when the workout is gone.
    public func addHeartRate(
        _ readings: [PhoneWorkout.HeartRate], toPhoneWorkoutAt startTime: Int
    ) async throws -> Bool {
        try await writer.write { db in
            guard try Self.phoneWorkout(startingAt: startTime, in: db) != nil else { return false }
            let insert = try db.cachedStatement(
                sql: "INSERT OR IGNORE INTO phone_workout_heart_rate (workout_start, time, bpm) VALUES (?, ?, ?)")
            for reading in readings { try insert.execute(arguments: [startTime, reading.time, reading.bpm]) }
            return true
        }
    }

    /// For a recording that was never saved. `deleteWorkout(phone:strap:)` also remembers that it was deleted.
    public func deletePhoneWorkout(startingAt startTime: Int) async throws {
        try await writer.write { db in
            guard let workout = try Self.phoneWorkout(startingAt: startTime, in: db) else { return }
            try db.execute(sql: "DELETE FROM phone_workout WHERE start_time = ?", arguments: [startTime])
            try Self.removeEdits(ofPhoneWorkoutAt: startTime, in: db)
            if workout.endTime != nil { try Self.removeResults(from: Self.day(of: workout), in: db) }
        }
    }

    /// Workouts nobody has ended yet, newest first.
    public func unfinishedPhoneWorkouts() async throws -> [PhoneWorkout] {
        try await writer.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM phone_workout WHERE end_time IS NULL ORDER BY start_time DESC"
            ).map(Self.phoneWorkout)
        }
    }

    /// Finished workouts that started on these local days, oldest first.
    public func phoneWorkouts(in days: ClosedRange<CalendarDay>) async throws -> [StoredPhoneWorkout] {
        try await writer.read { db in try Self.phoneWorkouts(in: days, db) }
    }

    /// In order of time.
    public func phoneWorkoutHeartRate(startingAt startTime: Int) async throws -> [PhoneWorkout.HeartRate] {
        try await writer.read { db in try Self.phoneWorkoutHeartRate(startingAt: startTime, in: db) }
    }

    static func phoneWorkouts(in days: ClosedRange<CalendarDay>, _ db: Database) throws -> [StoredPhoneWorkout] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT phone_workout.*, window_start, window_end,
                    \(WorkoutEdits.labels(of: "phone_workout", isPhone: true)) AS labels,
                    \(WorkoutEdits.company(of: "phone_workout", isPhone: true)) AS company,
                    (SELECT avg(bpm) FROM phone_workout_heart_rate WHERE workout_start = phone_workout.start_time
                        AND time >= ifnull(window_start, time) AND time < ifnull(window_end, time + 1)) AS average
                FROM phone_workout \(WorkoutEdits.joinWindow(of: "phone_workout", isPhone: true))
                WHERE end_time IS NOT NULL AND (phone_workout.start_time + utc_offset) / 86400 BETWEEN ? AND ?
                ORDER BY phone_workout.start_time
                """,
            arguments: [days.lowerBound.number, days.upperBound.number])
        return try rows.map { row in
            StoredPhoneWorkout(
                workout: try phoneWorkout(row), endTime: row["end_time"], averageHeartRate: row["average"],
                labels: try WorkoutEdits.labels(row["labels"]), window: WorkoutEdits.window(row),
                company: WorkoutEdits.company(row))
        }
    }

    static func phoneWorkoutHeartRate(startingAt startTime: Int, in db: Database) throws -> [PhoneWorkout.HeartRate] {
        try Row.fetchAll(
            db, sql: "SELECT time, bpm FROM phone_workout_heart_rate WHERE workout_start = ? ORDER BY time",
            arguments: [startTime]
        ).map { PhoneWorkout.HeartRate(time: $0[0], bpm: $0[1]) }
    }

    /// Daily results take only finished workouts, so they change when a workout ends.
    private static func update(_ workout: PhoneWorkout, in db: Database) throws -> Bool {
        guard let stored = try phoneWorkout(startingAt: workout.startTime, in: db) else { return false }
        try db.execute(
            sql: """
                UPDATE phone_workout SET end_time = ?, pauses = ?, paused_since = ?, battery_start = ?, battery_end = ?
                WHERE start_time = ?
                """,
            arguments: [
                workout.endTime, JSON.encode(workout.pauses.map { [$0.lowerBound, $0.upperBound] }),
                workout.pausedSince, workout.batteryAtStart, workout.batteryAtEnd, workout.startTime,
            ])
        if stored.endTime != workout.endTime { try removeResults(from: day(of: workout), in: db) }
        return true
    }

    static func day(of workout: PhoneWorkout) -> CalendarDay {
        CalendarDay(number: (workout.startTime + workout.utcOffset) / 86_400)
    }

    static func phoneWorkout(startingAt startTime: Int, in db: Database) throws -> PhoneWorkout? {
        try Row.fetchOne(db, sql: "SELECT * FROM phone_workout WHERE start_time = ?", arguments: [startTime])
            .map(phoneWorkout)
    }

    private static func phoneWorkout(_ row: Row) throws -> PhoneWorkout {
        let pauses: [[Int]] = try JSON.decode(row["pauses"])
        return PhoneWorkout(
            startTime: row["start_time"], utcOffset: row["utc_offset"], maximumHeartRate: row["max_heart_rate"],
            endTime: row["end_time"], pauses: pauses.map { $0[0]..<$0[1] }, pausedSince: row["paused_since"],
            batteryAtStart: row["battery_start"], batteryAtEnd: row["battery_end"])
    }
}
