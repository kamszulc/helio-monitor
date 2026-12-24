import Foundation
import GRDB
import HelioProtocol
import Testing

@testable import HelioStore

struct QueryTests {
    @Test func dayIsTheLocalOneWhereItWasMeasured() async throws {
        let database = try HelioDatabase()
        let edges = [midnight - 60, midnight, midnight + 86_340, midnight + 86_400].map { minute($0) }
        try await database.save(parsed(.activity(edges), next: nil), from: chunk(.activity), timeZone: warsaw)
        #expect(try await database.records(.activity, on: day) == Array(edges[1...2]))
        #expect(try await database.records(.activity, in: midnight..<midnight + 60) == [edges[1]])
        #expect(try await database.latest(.activity) == edges[3])
        #expect(try await database.latest(.stress) == nil)

        // The next day in Tokyo begins at 16:00 in Warsaw, so there 00:30 of the 12th is still the 11th at home.
        let abroad = minute((day.number + 2) * 86_400 - 9 * 3600 + 1800)
        try await database.save(parsed(.activity([abroad]), next: nil), from: chunk(.activity), timeZone: tokyo)
        let twelfth = CalendarDay(year: 2026, month: 12, day: 12)
        #expect(try await database.records(.activity, on: twelfth) == [abroad])
    }

    @Test func dayOfTheClockChangeHas25Hours() async throws {
        let database = try HelioDatabase()
        let sunday = CalendarDay(year: 2026, month: 10, day: 25)
        let start = sunday.number * 86_400 - 2 * 3600
        let minutes = (-1...25 * 60).map { minute(start + $0 * 60) }
        try await database.save(parsed(.activity(minutes), next: nil), from: chunk(.activity), timeZone: warsaw)
        #expect(try await database.records(.activity, on: sunday).count == 25 * 60)
    }

    @Test func summariesSkipMissingValuesAndDays() async throws {
        let database = try HelioDatabase()
        let dayAfterNext = midnight + 2 * 86_400
        let minutes = [
            minute(midnight, heartRate: 50, steps: 10), minute(midnight + 60, heartRate: nil, steps: 0),
            minute(midnight + 120, heartRate: 70, steps: nil),
            minute(midnight + 86_400, heartRate: nil, steps: nil),
            minute(dayAfterNext, heartRate: 90, steps: 7),
        ]
        try await database.save(parsed(.activity(minutes), next: nil), from: chunk(.activity), timeZone: warsaw)
        let days = day...CalendarDay(year: 2026, month: 12, day: 12)
        #expect(
            try await database.dailySummaries(of: .heartRate, in: days) == [
                DailySummary(day: day, count: 2, average: 60, minimum: 50, maximum: 70, sum: 120),
                DailySummary(day: days.upperBound, count: 1, average: 90, minimum: 90, maximum: 90, sum: 90),
            ])
        #expect(try await database.dailySummaries(of: .steps, in: days).map(\.sum) == [10, 7])
        #expect(try await database.dailySummaries(of: .steps, in: days, before: 60).map(\.sum) == [10, 7])
        #expect(try await database.dailySummaries(of: .heartRate, in: days, before: 120).map(\.maximum) == [50, 90])
        #expect(try await database.dailySummaries(of: .steps, in: days, before: 0).isEmpty)
        for metric in Metric.allCases { _ = try await database.dailySummaries(of: metric, in: days) }
    }

    @Test func newRecordsRemoveResultsOfTheirDayAndLater() async throws {
        let database = try HelioDatabase()
        let days = (9...11).map { CalendarDay(year: 2026, month: 12, day: $0) }
        func saveResults() async throws {
            for day in days { try await database.saveResult([day.day], kind: "recovery", on: day, version: 2) }
        }
        func resultDays(version: Int = 2) async throws -> [CalendarDay] {
            try await database.results([Int].self, kind: "recovery", in: days[0]...days[2], version: version)
                .keys.sorted()
        }
        try await saveResults()
        #expect(try await resultDays() == days)
        #expect(try await resultDays(version: 3).isEmpty)

        try await database.save(
            parsed(.activity([minute(midnight)]), next: nil), from: chunk(.activity), timeZone: warsaw)
        #expect(try await resultDays() == [days[0]])
        try await saveResults()
        try await database.save(UserProfile(birthYear: 1980))
        #expect(try await resultDays().isEmpty)
        try await saveResults()
        try await database.save(UserProfile(birthYear: 1980))
        #expect(try await resultDays() == days)
    }

    @Test func profileComesBack() async throws {
        let database = try HelioDatabase()
        #expect(try await database.profile() == nil)
        let profile = UserProfile(
            birthYear: 1980, sex: .male, heightCentimetres: 180, weightKilograms: 80.5, sleepNeedMinutes: 450)
        try await database.save(profile)
        #expect(try await database.profile() == profile)
    }

    @Test func ninetyDaysOfAYearOfMinutesLoadQuickly() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try HelioDatabase(url: folder.appending(path: "helio.sqlite"))
        let last = midnight + 86_400
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    WITH RECURSIVE m (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM m WHERE n < 365 * 1440)
                    INSERT INTO activity_minute
                    SELECT ? - n * 60, 3600, 80, n % 100, n % 50, 50 + n % 90, x'01020304', 0 FROM m
                    """, arguments: [last])
        }
        let days = CalendarDay(number: day.number - 89)...day
        let range = (last - 90 * 86_400)..<last

        // The fastest of many tries counts: a busy machine (other tests, builds) only ever adds time. The pause lets a
        // burst of load pass; the tries end as soon as both are within the limit.
        let limit = Duration.milliseconds(200)
        let clock = ContinuousClock()
        var load = Duration.seconds(99)
        var summary = Duration.seconds(99)
        for _ in 0..<30 {
            var count = 0
            load = min(
                load, try await clock.measure { count = try await database.records(.activity, in: range).count })
            #expect(count == 90 * 1440)
            summary = min(
                summary,
                try await clock.measure {
                    count = try await database.dailySummaries(of: .heartRate, in: days).count
                })
            #expect(count == 90)
            if load < limit, summary < limit { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        print("90 days of minutes: load \(load), summary \(summary)")
        #expect(load < limit)
        #expect(summary < limit)
    }

    /// Why those two are fast, checked without a clock: both seek by time instead of reading the whole table.
    @Test func longRangesAreFoundByTime() async throws {
        let database = try HelioDatabase()
        let plans = try await database.writer.read { db in
            nonisolated(unsafe) var statements: [String] = []
            db.trace { event in
                if case .statement(let statement) = event { statements.append(statement.expandedSQL) }
            }
            _ = try Series.activity.fetch("WHERE time >= ? AND time < ? ORDER BY time", [0, midnight], in: db)
            _ = try HelioDatabase.dailySummaries(of: .heartRate, in: day...day, db)
            db.trace()
            return try statements.map { sql in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(sql)").map { $0["detail"] as String }
            }
        }
        try #require(plans.count == 2)
        for plan in plans {
            #expect(plan.first?.hasPrefix("SEARCH activity_minute USING INTEGER PRIMARY KEY") == true, "\(plan)")
        }
        // The rows come out in the order of the key, without a sort.
        #expect(plans[0].count == 1, "\(plans[0])")
    }
}
