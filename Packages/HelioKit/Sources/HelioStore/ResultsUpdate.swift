import Foundation
import GRDB
import HelioProtocol

/// The database during `HelioDatabase.updateResults(_:)`. Do not keep it.
public struct ResultsUpdate {
    let db: Database

    public func profile() throws -> UserProfile? { try HelioDatabase.profile(in: db) }

    /// Records with a time in `range` (UTC epoch seconds), oldest first.
    public func records<Record>(_ series: Series<Record>, in range: Range<Int>) throws -> [Record] {
        try series.fetch("WHERE time >= ? AND time < ? ORDER BY time", [range.lowerBound, range.upperBound], in: db)
    }

    public func sleep(in days: ClosedRange<CalendarDay>) throws -> [SleepRecord] {
        try HelioDatabase.sleep(in: days, db)
    }

    public func workouts(in days: ClosedRange<CalendarDay>) throws -> [StoredWorkout] {
        try HelioDatabase.workouts(in: days, db)
    }

    public func workoutDetail(startingAt startTime: Int) throws -> WorkoutDetail? {
        try HelioDatabase.workout(startingAt: startTime, in: db)?.detail
    }

    /// Finished ones.
    public func phoneWorkouts(in days: ClosedRange<CalendarDay>) throws -> [StoredPhoneWorkout] {
        try HelioDatabase.phoneWorkouts(in: days, db)
    }

    public func phoneWorkoutHeartRate(startingAt startTime: Int) throws -> [PhoneWorkout.HeartRate] {
        try HelioDatabase.phoneWorkoutHeartRate(startingAt: startTime, in: db)
    }

    public func dailySummaries(of metric: Metric, in days: ClosedRange<CalendarDay>) throws -> [DailySummary] {
        try HelioDatabase.dailySummaries(of: metric, in: days, db)
    }

    /// See `HelioDatabase.importedHeartRateMinutes(in:)`.
    public func importedHeartRateMinutes(in days: ClosedRange<CalendarDay>) throws -> [CalendarDay: Int] {
        try HelioDatabase.importedHeartRateMinutes(in: days, db)
    }

    /// The first day with activity or sleep, nil without any.
    public func firstDay() throws -> CalendarDay? {
        let activity = try Int.fetchOne(
            db, sql: "SELECT (time + utc_offset) / 86400 FROM activity_minute ORDER BY time LIMIT 1")
        let sleep = try String.fetchOne(db, sql: "SELECT min(day) FROM sleep_day").flatMap { CalendarDay($0) }
        return [activity.map(CalendarDay.init(number:)), sleep].compactMap(\.self).min()
    }

    /// Local midnight to local midnight in UTC epoch seconds, by the offsets the activity of the day was recorded
    /// with: other than 24 hours after a clock change or a journey. Nil for a day without activity records.
    public func timeRange(of day: CalendarDay) throws -> Range<Int>? {
        func offset(_ order: String) throws -> Int? {
            try Int.fetchOne(
                db, sql: "SELECT utc_offset FROM activity_minute WHERE \(LocalDays.condition) ORDER BY time \(order)",
                arguments: LocalDays.arguments(day...day))
        }
        guard let first = try offset("ASC LIMIT 1"), let last = try offset("DESC LIMIT 1") else { return nil }
        let start = day.number * 86_400 - first
        return start..<max(start, (day.number + 1) * 86_400 - last)
    }

    /// See `HelioDatabase.saveResult(_:kind:on:version:)`.
    public func save(_ value: some Encodable, kind: String, on day: CalendarDay, version: Int) throws {
        try HelioDatabase.saveResult(value, kind: kind, on: day, version: version, in: db)
    }

    public func results<Value: Decodable>(
        _ type: Value.Type = Value.self, kind: String, in days: ClosedRange<CalendarDay>, version: Int
    ) throws -> [CalendarDay: Value] {
        try HelioDatabase.results(type, kind: kind, in: days, version: version, db)
    }

    /// The days that have a result, without reading the results.
    public func resultDays(kind: String, version: Int) throws -> Set<CalendarDay> {
        let days = try String.fetchAll(
            db, sql: "SELECT day FROM daily_result WHERE kind = ? AND algorithm_version = ?",
            arguments: [kind, version])
        return Set(days.compactMap { CalendarDay($0) })
    }
}

extension HelioDatabase {
    /// Works out results in one transaction: no new record or profile can come between reading and saving, so a
    /// saved result always matches the records. Other writers wait meanwhile. An error undoes everything.
    public func updateResults<Value: Sendable>(
        _ work: @escaping @Sendable (ResultsUpdate) throws -> Value
    ) async throws -> Value {
        try await writer.write { db in try work(ResultsUpdate(db: db)) }
    }
}
