import Foundation
import GRDB
import HelioAnalytics
import HelioProtocol
import HelioSync
import Testing

@testable import HelioDemo
@testable import HelioStore

/// Two made-up years read from files and saved next to what the strap recorded.
@Suite struct ZeppImportTests {
    private let timeZone = TimeZone(identifier: "Europe/Warsaw")!
    private let now = Date(timeIntervalSince1970: 1_796_892_060)
    private var today: CalendarDay { CalendarDay(epochSeconds: Int(now.timeIntervalSince1970), timeZone: timeZone) }
    private func day(_ back: Int) -> CalendarDay { CalendarDay(number: today.number - back) }

    private func export(last: Int, days: Int) async throws -> ImportedHistory {
        let folder = URL.temporaryDirectory.appending(path: "ZeppImport-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try DemoZeppExport(last: day(last), days: days, timeZone: timeZone).write(to: folder)
        let read = try await ZeppExport.read([folder], timeZone: timeZone, now: now)
        #expect(read.skippedRows == 0 && read.unknownFiles.isEmpty)
        #expect(read.unusedFiles == ["BODY_1.csv"])
        return read.history
    }

    private func contents(_ database: HelioDatabase) async throws -> [String: Int] {
        try await database.writer.read { db in
            try Schema.dataTables(db).reduce(into: [:]) { all, table in
                var hasher = Hasher()
                let rows = try Row.fetchCursor(db, sql: "SELECT * FROM \(table)")
                while let row = try rows.next() { hasher.combine(Array(row.databaseValues)) }
                all[table] = hasher.finalize()
            }
        }
    }

    @Test func twoYearsInAndOut() async throws {
        let database = try await DemoData(.goodNight, now: now, timeZone: timeZone).makeDatabase()
        let before = try await contents(database)
        let recorded = try #require(try await database.firstDataDay())
        let history = try await export(last: 30, days: 730)
        #expect(history.nights.count == 730)

        let expected = try await database.preview(history, timeZone: timeZone)
        #expect(try await contents(database) == before)
        let outcome = try await database.save(history, timeZone: timeZone)
        #expect(outcome == expected && outcome.hasChanges)
        // The strap has recorded some of these days itself.
        #expect(outcome.nights.recorded > 20 && outcome.nights.new > 600)
        #expect(outcome.nights.recorded + outcome.nights.new == 730)
        #expect(outcome.workouts.new > 250)
        try await database.updateDailyResults(now: now, timeZone: timeZone)
        try await database.updateKinds(now: now)
        let after = try await contents(database)

        // The same again changes nothing, not even the results.
        let again = try await database.save(history, timeZone: timeZone)
        #expect(again.workouts.new == 0 && again.nights.new == 0 && again.days.new == 0 && !again.hasChanges)
        #expect(try await contents(database) == after)

        // A year ago there are now workouts with a kind, nights and the resting heart rate worked out from them.
        let year = day(380)...day(360)
        let trainings = try await database.strapTrainings(in: year).trainings
        #expect(trainings.count == 9)
        #expect(trainings.allSatisfy { $0.isImported && $0.averageHeartRate != nil })
        #expect(Set(trainings.map { $0.kind?.kind }) == [.bjj, .gym, .running])
        #expect(Set(trainings.map { $0.kind?.source }) == [.hour, .sport])
        let nights = try await database.nights(in: year)
        #expect(nights.count == 21)
        #expect(nights.values.allSatisfy { $0.minutesAsleep == 425 && $0.restingHeartRate != nil })
        // Neither is in an export, and a pulse every few minutes is too little for a load.
        #expect(nights.values.allSatisfy { $0.rmssd == nil })
        #expect(try await database.dailyLoads(in: year).isEmpty)
        #expect(try await database.importedSteps(in: year).count == 21)
        #expect(try await database.energies(in: year).values.allSatisfy { $0.withheld == .imported })

        let totals = try #require(try await database.importedTotals())
        #expect(totals.nights == outcome.nights.new && totals.workouts == outcome.workouts.new)
        // The first night began the evening before.
        #expect(totals.range.lowerBound == day(760))

        try await database.removeImport()
        #expect(try await database.importedTotals() == nil)
        #expect(try await database.firstDataDay() == recorded)
        try await database.updateDailyResults(now: now, timeZone: timeZone)
        try await database.updateKinds(now: now)
        let left = try await contents(database)
        #expect(left.filter { before[$0.key] != $0.value }.keys.sorted() == [])
    }
}
