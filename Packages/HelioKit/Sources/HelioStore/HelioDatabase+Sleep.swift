import Foundation
import GRDB
import HelioProtocol

extension HelioDatabase {
    /// The night that ended on `day` and the naps of that day. Nil: the strap said nothing about it. A record
    /// without `mainSleep` and naps means it saw no sleep.
    public func sleep(on day: CalendarDay) async throws -> SleepRecord? {
        try await sleep(in: day...day).first
    }

    /// Oldest first.
    public func sleep(in days: ClosedRange<CalendarDay>) async throws -> [SleepRecord] {
        try await writer.read { db in try Self.sleep(in: days, db) }
    }

    /// The newest record of a day replaces the whole day: stages and naps it does not have were withdrawn.
    static func saveSleep(_ records: [SleepRecord], timeZone: TimeZone, in db: Database) throws -> CalendarDay? {
        var firstChanged: CalendarDay?
        for record in records {
            let stored = try sleep(in: record.day...record.day, db).first
            let isImported = try Bool.fetchOne(
                db, sql: "SELECT is_imported FROM sleep_day WHERE day = ?", arguments: [record.day.description])
            // The strap's own record is better than an imported one.
            if isImported != true, let stored, stored.time > record.time || stored == record { continue }
            try insert(record, timeZone: timeZone, in: db)
            firstChanged = min(firstChanged ?? record.day, record.day)
        }
        return firstChanged
    }

    static func insert(
        _ record: SleepRecord, timeZone: TimeZone, isImported: Bool = false, in db: Database
    ) throws {
        let day = record.day.description
        let main = record.mainSleep
        try db.execute(sql: "DELETE FROM sleep_day WHERE day = ?", arguments: [day])
        try db.execute(
            sql: """
                INSERT INTO sleep_day (day, time, utc_offset, belong_time, version, start_time, end_time, on_bed,
                    off_bed, average_heart_rate, score, rem_minutes, light_minutes, deep_minutes, awake_minutes,
                    is_imported)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                day, record.time, timeZone.utcOffset(at: main?.end ?? record.belongTime), record.belongTime,
                record.version, main?.start, main?.end, main?.onBed, main?.offBed, main?.averageHeartRate,
                main?.score, main?.remMinutes, main?.lightMinutes, main?.deepMinutes, main?.awakeMinutes,
                isImported,
            ])
        try insert(main?.stages ?? [], day: day, nap: 0, in: db)
        for (index, nap) in record.naps.enumerated() {
            try db.execute(
                sql: "INSERT INTO sleep_nap (day, nap, start_time, end_time) VALUES (?, ?, ?, ?)",
                arguments: [day, index + 1, nap.start, nap.end])
            try insert(nap.stages, day: day, nap: index + 1, in: db)
        }
    }

    private static func insert(_ stages: [SleepStage], day: String, nap: Int, in db: Database) throws {
        for (position, stage) in stages.enumerated() {
            try db.execute(
                sql: """
                    INSERT INTO sleep_stage (day, nap, position, kind, start_time, end_time) VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [day, nap, position, stage.kind.rawValue, stage.start, stage.end])
        }
    }

    static func sleep(in days: ClosedRange<CalendarDay>, _ db: Database) throws -> [SleepRecord] {
        let range: StatementArguments = [days.lowerBound.description, days.upperBound.description]
        struct Period: Hashable {
            let day: String
            let nap: Int
        }
        let stageRows = try Row.fetchAll(
            db,
            sql: """
                SELECT day, nap, kind, start_time, end_time FROM sleep_stage
                WHERE day BETWEEN ? AND ? ORDER BY day, nap, position
                """, arguments: range)
        let stages = Dictionary(grouping: stageRows) { Period(day: $0[0], nap: $0[1]) }.mapValues { rows in
            rows.compactMap { row in
                SleepStage.Kind(rawValue: row[2]).map { SleepStage(kind: $0, start: row[3], end: row[4]) }
            }
        }
        let napRows = try Row.fetchAll(
            db,
            sql: """
                SELECT day, nap, start_time, end_time FROM sleep_nap WHERE day BETWEEN ? AND ? ORDER BY day, nap
                """, arguments: range)
        let naps = Dictionary(grouping: napRows) { $0[0] as String }.mapValues { rows in
            rows.map { row in
                SleepRecord.Nap(
                    stages: stages[Period(day: row[0], nap: row[1])] ?? [], start: row[2], end: row[3])
            }
        }
        let dayRows = try Row.fetchAll(
            db, sql: "SELECT * FROM sleep_day WHERE day BETWEEN ? AND ? ORDER BY day", arguments: range)
        return dayRows.compactMap { row in
            let key: String = row["day"]
            guard let day = CalendarDay(key) else { return nil }
            var main: SleepRecord.MainSleep?
            if let start = row["start_time"] as Int?, let end = row["end_time"] as Int? {
                main = SleepRecord.MainSleep(
                    start: start, end: end, onBed: row["on_bed"], offBed: row["off_bed"],
                    stages: stages[Period(day: key, nap: 0)] ?? [], averageHeartRate: row["average_heart_rate"],
                    score: row["score"], remMinutes: row["rem_minutes"], lightMinutes: row["light_minutes"],
                    deepMinutes: row["deep_minutes"], awakeMinutes: row["awake_minutes"])
            }
            return SleepRecord(
                time: row["time"], day: day, belongTime: row["belong_time"], version: row["version"],
                mainSleep: main, naps: naps[key] ?? [])
        }
    }
}
