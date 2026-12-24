import Foundation
import GRDB
import HelioLanguage
import HelioProtocol
import HelioTestSupport
import Testing

@testable import HelioStore

@Suite struct ImportTests {
    private let start = midnight + 36_000

    private func imported(at time: Int? = nil, seconds: Int = 1800, calories: Int? = 250) -> ImportedWorkout {
        ImportedWorkout(
            startTime: time ?? start, utcOffset: 3600, sport: 52, seconds: seconds, calories: calories,
            distanceMetres: 1200)
    }

    private func save(
        _ database: HelioDatabase, workouts: [ImportedWorkout] = [], nights: [SleepRecord] = [],
        minutes: [ImportedMinute] = [], steps: [CalendarDay: Int] = [:]
    ) async throws -> ImportOutcome {
        let history = ImportedHistory(workouts: workouts, nights: nights, minutes: minutes, dailySteps: steps)
        #expect(try await database.preview(history, timeZone: warsaw).workouts == database.preview(history).workouts)
        return try await database.save(history, timeZone: warsaw)
    }

    private func strap(_ database: HelioDatabase, _ workout: StrapWorkout) async throws {
        try await database.save(.success(workout), nextCursor: workout.summary.startTime + 1)
    }

    private func imported(_ time: Int, heartRate: Int? = nil, steps: Int? = nil) -> ImportedMinute {
        ImportedMinute(time: time, utcOffset: 3600, heartRate: heartRate, steps: steps)
    }

    @Test func aWorkoutIsListedWithWhatTheExportSays() async throws {
        let database = try HelioDatabase()
        let minutes = [(-60, 200), (0, 100), (600, 121), (1800, 200)]
        let outcome = try await save(
            database, workouts: [imported()], minutes: minutes.map { imported(start + $0, heartRate: $1) })
        #expect(outcome.workouts == .init(new: 1))
        #expect(outcome.days == .init(new: 1))
        let workout = try #require(try await database.workouts(in: day...day).first)
        #expect(workout.isImported && !workout.hasDetail && workout.effect == nil)
        #expect(workout.distanceMetres == 1200 && workout.summary.calories == 250)
        #expect(workout.summary.averageHeartRate == 111 && workout.summary.maximumHeartRate == 121)
        #expect(workout.kind == WorkoutKindLabel(.gym, .sport))
        #expect(try await database.records(.activity, on: day).allSatisfy { $0.kind == nil && $0.rawSleep.isEmpty })
    }

    // MARK: - Overlaps

    @Test func theStrapAndThePhoneWin() async throws {
        let database = try HelioDatabase()
        try await strap(database, workout())
        let phone = start + 20_000
        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: phone, utcOffset: 3600, maximumHeartRate: nil, endTime: phone + 1800))
        let outcome = try await save(
            database,
            workouts: [
                imported(at: start), imported(at: start + 120), imported(at: phone - 300), imported(at: start + 1700),
                // Shares half with the one before.
                imported(at: start + 1800),
            ])
        #expect(outcome.workouts == .init(new: 1, imported: 1, recorded: 3))
        let stored = try await database.workouts(in: day...day)
        #expect(stored.map(\.summary.startTime) == [start, start + 1700])
        #expect(stored.map(\.isImported) == [false, true])
        #expect(stored[0].summary.calories == 200)
    }

    @Test func aWorkoutDeletedFromTheStrapDoesNotComeFromTheExport() async throws {
        let database = try HelioDatabase()
        try await strap(database, workout())
        try await database.deleteWorkout(phone: nil, strap: [start])
        let outcome = try await save(database, workouts: [imported(at: start + 60)])
        #expect(outcome.workouts == .init(recorded: 1))
        #expect(try await database.workouts(in: day...day).allSatisfy { $0.isDeleted })
    }

    @Test func aDeletedImportStaysDeleted() async throws {
        let database = try HelioDatabase()
        _ = try await save(database, workouts: [imported()])
        try await database.deleteWorkout(phone: nil, strap: [start])
        func isGone() async throws -> Bool {
            try await database.workouts(in: day...day).allSatisfy { $0.isDeleted }
        }
        #expect(try await save(database, workouts: [imported()]).deletedWorkouts == 1)
        #expect(try await isGone())
        try await database.removeImport()
        #expect(try await database.workouts(in: day...day).isEmpty)
        #expect(try await save(database, workouts: [imported()]).workouts == .init())
        #expect(try await isGone())
        #expect(try await database.importedTotals() == nil)
        // The strap sends it only later, a little shifted.
        try await strap(database, workout(at: start + 90))
        #expect(try await database.workouts(in: day...day).map(\.summary.startTime) == [start + 90])
        #expect(try await isGone())
    }

    @Test(arguments: [0, 90]) func theStrapTakesOverWithTheMarks(shift: Int) async throws {
        let database = try HelioDatabase()
        _ = try await save(database, workouts: [imported()])
        try await database.setKind(.bjj, source: .manual, of: .strap([start]))
        try await database.setKind(.gym, source: .hourBeforeRules, of: .strap([start]))
        try await database.setCompany(.partner, of: .strap([start]), alsoRecordedAt: [])
        try await strap(database, workout(at: start + shift))
        let stored = try await database.workouts(in: day...day)
        #expect(stored.count == 1)
        let workout = try #require(stored.first)
        #expect(!workout.isImported && workout.distanceMetres == nil && workout.summary.averageHeartRate == 130)
        #expect(workout.kind == WorkoutKindLabel(.bjj, .manual) && workout.company == .partner)
        #expect(workout.labels.contains(WorkoutKindLabel(.gym, .hourBeforeRules)))
        #expect(try await save(database, workouts: [imported()]).workouts == .init(recorded: 1))
        try await database.removeImport()
        #expect(try await database.workouts(in: day...day).count == 1)
    }

    /// A few minutes the strap noticed by itself are not the whole workout, but all its pieces together are.
    @Test func aShortRecordDoesNotReplaceALongWorkout() async throws {
        let long = imported(seconds: 5400)
        for isImportFirst in [true, false] {
            let database = try HelioDatabase()
            if isImportFirst { _ = try await save(database, workouts: [long]) }
            try await strap(database, workout(at: start + 600))
            if !isImportFirst { _ = try await save(database, workouts: [long]) }
            let both = try await database.workouts(in: day...day)
            #expect(both.map(\.isImported) == [true, false])
            #expect(try await save(database, workouts: [long]).workouts == .init(imported: 1))

            try await strap(database, workout(at: start + 3000))
            let pieces = try await database.workouts(in: day...day)
            #expect(pieces.map(\.summary.startTime) == [start + 600, start + 3000])
            #expect(try await save(database, workouts: [long]).workouts == .init(recorded: 1))
        }
    }

    /// The import holds more of the workout than the phone did, and was left out while the phone had it.
    @Test func aWorkoutDeletedFromThePhoneDoesNotComeFromTheExport() async throws {
        let database = try HelioDatabase()
        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: start + 600, utcOffset: 3600, maximumHeartRate: nil, endTime: start + 2400))
        let long = imported(seconds: 5400)
        #expect(try await save(database, workouts: [long]).workouts == .init(recorded: 1))
        try await database.deleteWorkout(phone: start + 600)
        #expect(try await save(database, workouts: [long]).deletedWorkouts == 1)
        #expect(try await database.workouts(in: day...day).allSatisfy { $0.isDeleted })
    }

    @Test func minutesOfTheStrapWinInBothOrders() async throws {
        let database = try HelioDatabase()
        func sync(_ times: [Int]) async throws {
            try await database.save(
                parsed(.activity(times.map { minute($0) }), next: nil), from: chunk(.activity), timeZone: warsaw)
        }
        try await sync([midnight])
        let minutes = (0..<3).map { imported(midnight + $0 * 60, heartRate: 90, steps: 7) }
        _ = try await save(database, minutes: minutes)
        #expect(try await database.records(.activity, on: day).map(\.heartRate) == [60, 90, 90])
        try await sync([midnight + 60])
        #expect(try await save(database, minutes: minutes).days == .init(imported: 1))
        #expect(try await database.records(.activity, on: day).map(\.heartRate) == [60, 60, 90])
        try await database.removeImport()
        #expect(try await database.records(.activity, on: day).map(\.time) == [midnight, midnight + 60])
    }

    @Test func filesChosenOneAfterAnotherAddUp() async throws {
        let database = try HelioDatabase()
        _ = try await save(database, minutes: [imported(midnight, heartRate: 70)])
        let outcome = try await save(database, minutes: [imported(midnight, steps: 12)])
        #expect(outcome.days == .init(imported: 1) && outcome.hasChanges)
        let stored = try #require(try await database.records(.activity, on: day).first)
        #expect(stored.heartRate == 70 && stored.steps == 12)
    }

    @Test func theNightOfTheStrapWinsInBothOrders() async throws {
        let database = try HelioDatabase()
        // Written later than the strap's, which must not matter.
        let night = sleep(written: midnight + 90_000, score: nil)
        #expect(try await save(database, nights: [night]).nights == .init(new: 1))
        #expect(try await database.importedNights() == [day])
        #expect(try await database.sleep(on: day) == night)
        let recorded = sleep(written: midnight + 30_000, naps: 1)
        try await database.save(parsed(.sleep([recorded]), next: nil), from: chunk(.sleep), timeZone: warsaw)
        #expect(try await database.sleep(on: day) == recorded)
        #expect(try await save(database, nights: [night]).nights == .init(recorded: 1))
        try await database.removeImport()
        #expect(try await database.sleep(on: day) == recorded)
    }

    @Test func aDayTheStrapCountedNeedsNoTotal() async throws {
        let database = try HelioDatabase()
        try await database.save(
            parsed(.activity((0..<1440).map { minute(midnight + $0 * 60) }), next: nil), from: chunk(.activity),
            timeZone: warsaw)
        let next = CalendarDay(number: day.number + 1)
        let outcome = try await save(database, steps: [day: 5000, next: 6000])
        #expect(outcome.days == .init(new: 1, recorded: 1))
        #expect(try await database.importedSteps(in: day...next) == [next: 6000])
    }

    // MARK: - Interrupted, undone

    @Test func aCancelledImportLeavesNothing() async throws {
        let database = try HelioDatabase()
        let before = try await database.contents()
        let history = ImportedHistory(
            workouts: [imported()], minutes: (0..<200_000).map { imported(midnight - $0 * 60, heartRate: 60) })
        let task = Task { try await database.save(history, timeZone: warsaw) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(try await database.contents() == before)
    }

    @Test func undoKeepsWhatTheUserSaid() async throws {
        let database = try HelioDatabase()
        _ = try await save(database, workouts: [imported()])
        try await database.setKind(.bjj, source: .manual, of: .strap([start]))
        try await database.setKind(.gym, source: .hour, of: .strap([start]))
        try await database.removeImport()
        #expect(try await database.contents().keys.sorted() == ["workout_kind"])
        _ = try await save(database, workouts: [imported()])
        let workout = try #require(try await database.workouts(in: day...day).first)
        #expect(workout.kind == WorkoutKindLabel(.bjj, .manual))
        #expect(!workout.labels.contains { $0.source == .hour })
    }

    @Test(.language(.polish)) func theFilesSayWhereRowsAreFrom() async throws {
        let database = try HelioDatabase()
        try await strap(database, workout())
        _ = try await save(database, workouts: [imported(at: start + 9000)])
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try #require(try await database.exportCSV([.workouts], to: folder).first)
        let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\r\n")
        #expect(lines[0].hasSuffix("Dystans [m];Źródło zapisu"))
        #expect(lines[1].hasSuffix(";opaska") && lines[2].hasSuffix("1200,0;Zepp"))
    }
}
