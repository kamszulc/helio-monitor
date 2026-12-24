import Foundation
import GRDB
import HelioAnalytics
import HelioProtocol
import HelioSync
import Testing

@testable import HelioDemo
@testable import HelioStore

/// A new version of the app over the data of an older one.
@Suite struct UpgradeTests {
    /// The last migration of version 1, and the ones after it.
    @Test(arguments: [
        "phone_workout", "workout_kind_window_deletion", "workout_places", "kind_by_hour", "workout_company",
        "zepp_import",
    ])
    func nothingIsLost(since migration: String) async throws {
        let now = Date(timeIntervalSince1970: 1_796_892_060)
        let timeZone = try #require(TimeZone(identifier: "Europe/Warsaw"))
        let sample = try await DemoData(.goodNight, now: now, timeZone: timeZone).makeDatabase()
        let start = Int(now.timeIntervalSince1970) - 90_000
        try await sample.startPhoneWorkout(
            PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: 180, endTime: start + 1200))
        #expect(
            try await sample.addHeartRate((0..<1200).map { .init(time: start + $0, bpm: 140) }, toPhoneWorkoutAt: start)
        )
        try await sample.updateDailyResults(now: now, timeZone: timeZone)

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        let old = try DatabaseQueue(path: url.path)
        try Schema.migrator.migrate(old, upTo: migration)
        let tables = try await old.read { db in try Schema.dataTables(db) }
        // Tables that others point to come first.
        var copied: [String: Int] = [:]
        for table in tables.sorted(by: { $0.count < $1.count }) {
            // Without the columns that came later.
            let names = try await old.read { db in try db.columns(in: table).map(\.name).joined(separator: ", ") }
            let rows = try await sample.writer.read { db in
                try Row.fetchAll(db, sql: "SELECT \(names) FROM \(table)").map { row in
                    (columns: Array(row.columnNames), values: Array(row.databaseValues))
                }
            }
            copied[table] = rows.count
            try await old.write { db in
                for row in rows {
                    let marks = Array(repeating: "?", count: row.values.count).joined(separator: ", ")
                    try db.execute(
                        sql: "INSERT INTO \(table) (\(row.columns.joined(separator: ", "))) VALUES (\(marks))",
                        arguments: StatementArguments(row.values))
                }
            }
        }
        try await old.write { db in try db.execute(sql: "UPDATE daily_result SET algorithm_version = 1") }
        try old.close()
        #expect(copied["phone_workout_heart_rate"] == 1200)
        #expect(try #require(copied["workout"]) > 10)

        let database = try HelioDatabase(url: url)
        let kept = try await database.writer.read { db in
            try tables.reduce(into: [String: Int]()) { counts, table in
                counts[table] = try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)")
            }
        }
        #expect(kept == copied)
        // Its first sync did not ask for everything, so the next one reaches back.
        let states = try await database.syncStates()
        #expect(states[.hrvSDNN]?.cursor != nil && states[.hrvSDNN]?.isPastRead == false)
        #expect(try await database.profile() == sample.profile())

        // Results of the older formulas are not shown, and all of them are worked out again.
        let today = CalendarDay(epochSeconds: Int(now.timeIntervalSince1970), timeZone: timeZone)
        let days = CalendarDay(number: today.number - 89)...today
        #expect(try await database.recoveries(in: days).isEmpty)
        try await database.updateDailyResults(now: now, timeZone: timeZone)
        try await database.updateKinds(now: now)
        #expect(try await database.recoveries(in: days) == sample.recoveries(in: days))
        #expect(try await database.trainingReadiness(in: days) == sample.trainingReadiness(in: days))
        #expect(try await database.phoneWorkouts(in: days).count == 1)
        let trainings = try await database.strapTrainings(in: days).trainings
        #expect(trainings.map(\.start) == (try await sample.strapTrainings(in: days)).trainings.map(\.start))
    }
}
