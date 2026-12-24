import Foundation
import GRDB
import HelioProtocol

/// A measure that can be summed up per day, for trends.
public enum Metric: String, CaseIterable, Sendable {
    /// Of every minute.
    case heartRate
    case steps, stress, spo2, sleepSpO2, skinTemperature, breathRate
    case hrvRMSSD, hrvSDNN
    /// The strap's own.
    case restingHeartRate, dailyMaxHeartRate

    var source: (table: String, column: String) {
        switch self {
        case .heartRate: ("activity_minute", "heart_rate")
        case .steps: ("activity_minute", "steps")
        case .stress: ("stress", "stress")
        case .spo2: ("spo2", "percent")
        case .sleepSpO2: ("sleep_spo2", "percent")
        case .skinTemperature: ("skin_temperature", "skin_celsius")
        case .breathRate: ("breath_rate", "breaths_per_minute")
        case .hrvRMSSD: ("hrv_rmssd", "milliseconds")
        case .hrvSDNN: ("hrv_sdnn", "milliseconds")
        case .restingHeartRate: ("resting_heart_rate", "heart_rate")
        case .dailyMaxHeartRate: ("daily_max_heart_rate", "heart_rate")
        }
    }
}

public struct DailySummary: Equatable, Sendable {
    public let day: CalendarDay
    /// Number of values, always at least 1.
    public let count: Int
    public let average: Double
    public let minimum: Double
    public let maximum: Double
    public let sum: Double
}

extension HelioDatabase {
    /// Records with a time in `range` (UTC epoch seconds), oldest first. For a night, from falling asleep to waking.
    public func records<Record>(_ series: Series<Record>, in range: Range<Int>) async throws -> [Record] {
        try await writer.read { db in
            try series.fetch(
                "WHERE time >= ? AND time < ? ORDER BY time", [range.lowerBound, range.upperBound], in: db)
        }
    }

    /// Records of one day by the clock at the place where they were measured.
    public func records<Record>(_ series: Series<Record>, on day: CalendarDay) async throws -> [Record] {
        try await writer.read { db in
            try series.fetch("WHERE \(LocalDays.condition) ORDER BY time", LocalDays.arguments(day...day), in: db)
        }
    }

    public func latest<Record>(_ series: Series<Record>) async throws -> Record? {
        try await writer.read { db in try series.fetch("ORDER BY time DESC LIMIT 1", [], in: db).first }
    }

    /// One summary per local day, oldest first. A day without data is not in the list.
    /// - Parameter secondOfDay: Only what was measured earlier in each day, by the local clock. Compares a day that
    ///   is not over yet with the same part of other days.
    public func dailySummaries(
        of metric: Metric, in days: ClosedRange<CalendarDay>, before secondOfDay: Int = 86_400
    ) async throws -> [DailySummary] {
        try await writer.read { db in try Self.dailySummaries(of: metric, in: days, before: secondOfDay, db) }
    }

    /// The same for several metrics, whole days only. Those measured together are read together: over two years a
    /// table of minutes has a million rows, and reading it takes far longer than adding them up.
    public func dailySummaries(
        of metrics: [Metric], in days: ClosedRange<CalendarDay>
    ) async throws -> [Metric: [DailySummary]] {
        try await writer.read { db in
            var summaries = Dictionary(uniqueKeysWithValues: metrics.map { ($0, [DailySummary]()) })
            for (table, metrics) in Dictionary(grouping: metrics, by: \.source.table) {
                let values = metrics.map(\.source.column).map {
                    "count(\($0)), avg(\($0)), min(\($0)), max(\($0)), sum(\($0))"
                }
                let sql = """
                    SELECT (time + utc_offset) / 86400 AS day_number, \(values.joined(separator: ", "))
                    FROM \(table) WHERE \(LocalDays.condition) GROUP BY day_number ORDER BY day_number
                    """
                let rows = try Row.fetchCursor(db, sql: sql, arguments: LocalDays.arguments(days))
                while let row = try rows.next() {
                    for (index, metric) in metrics.enumerated() where row[1 + 5 * index] as Int > 0 {
                        summaries[metric]?.append(DailySummary(row, valuesAt: 1 + 5 * index))
                    }
                }
            }
            return summaries
        }
    }

    /// The oldest day with anything the app shows: activity, sleep, a resting heart rate or a workout. Nil without any.
    public func firstDataDay() async throws -> CalendarDay? {
        let workout = try await firstWorkoutDay()
        let other = try await writer.read { db in
            // By the primary key, so only one row of each is read.
            let days = try ["activity_minute", "resting_heart_rate"].compactMap { table in
                try Int.fetchOne(
                    db, sql: "SELECT (time + utc_offset) / 86400 FROM \(table) ORDER BY time LIMIT 1"
                ).map(CalendarDay.init(number:))
            }
            let night = try String.fetchOne(
                db,
                sql: """
                    SELECT min(day) FROM sleep_day
                    WHERE start_time IS NOT NULL OR day IN (SELECT day FROM sleep_nap)
                    """
            ).flatMap { CalendarDay($0) }
            let imported = try String.fetchOne(db, sql: "SELECT min(day) FROM imported_day").flatMap { CalendarDay($0) }
            return days + [night, imported].compactMap(\.self)
        }
        return (other + [workout].compactMap(\.self)).min()
    }

    static func dailySummaries(
        of metric: Metric, in days: ClosedRange<CalendarDay>, before secondOfDay: Int = 86_400, _ db: Database
    ) throws -> [DailySummary] {
        let (table, column) = metric.source
        let sql = """
            SELECT (time + utc_offset) / 86400 AS day_number,
                count(\(column)), avg(\(column)), min(\(column)), max(\(column)), sum(\(column))
            FROM \(table) WHERE \(LocalDays.condition) AND (time + utc_offset) % 86400 < ?
            GROUP BY day_number HAVING count(\(column)) > 0 ORDER BY day_number
            """
        return try Row.fetchAll(db, sql: sql, arguments: LocalDays.arguments(days) + [secondOfDay]).map { row in
            DailySummary(row, valuesAt: 1)
        }
    }
}

extension DailySummary {
    /// The number of the day comes first in the row.
    fileprivate init(_ row: Row, valuesAt index: Int) {
        self.init(
            day: CalendarDay(number: row[0]), count: row[index], average: row[index + 1], minimum: row[index + 2],
            maximum: row[index + 3], sum: row[index + 4])
    }
}

/// Rows of whole local days, whatever offset each was recorded with.
enum LocalDays {
    /// The plain range of times lets SQLite use the primary key.
    static let condition = "time >= ? AND time < ? AND (time + utc_offset) / 86400 BETWEEN ? AND ?"

    static func arguments(_ days: ClosedRange<CalendarDay>) -> StatementArguments {
        let first = days.lowerBound.number
        let last = days.upperBound.number
        // UTC-12 to UTC+14.
        return [first * 86_400 - 14 * 3600, (last + 1) * 86_400 + 12 * 3600, first, last]
    }
}

extension Series {
    func fetch(_ clause: String, _ arguments: StatementArguments, in db: Database) throws -> [Record] {
        let rows = try Row.fetchCursor(db, sql: "\(selection) \(clause)", arguments: arguments)
        var records: [Record] = []
        while let row = try rows.next() { records.append(try record(row)) }
        return records
    }
}
