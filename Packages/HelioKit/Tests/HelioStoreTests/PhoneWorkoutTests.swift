import Foundation
import HelioLanguage
import HelioProtocol
import HelioTestSupport
import Testing

@testable import HelioStore

struct PhoneWorkoutTests {
    private let start = midnight + 36_000

    private func readings(_ count: Int) -> [PhoneWorkout.HeartRate] {
        (0..<count).map { PhoneWorkout.HeartRate(time: start + $0, bpm: 100 + $0) }
    }

    @Test func aWorkoutSurvivesTheEndOfTheApp() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        var workout = PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: 185, batteryAtStart: 80)
        do {
            let database = try HelioDatabase(url: url)
            try await database.startPhoneWorkout(workout)
            #expect(try await database.addHeartRate(readings(3), toPhoneWorkoutAt: start))
            workout.pauses = [start + 5..<start + 9]
            workout.pausedSince = start + 20
            #expect(try await database.updatePhoneWorkout(workout))
        }
        let database = try HelioDatabase(url: url)
        #expect(try await database.unfinishedPhoneWorkouts() == [workout])
        #expect(try await database.phoneWorkouts(in: day...day).isEmpty)
        // Saving the same readings again changes nothing.
        #expect(try await database.addHeartRate(readings(4), toPhoneWorkoutAt: start))
        #expect(try await database.phoneWorkoutHeartRate(startingAt: start) == readings(4))

        workout.pausedSince = nil
        workout.endTime = start + 20
        workout.batteryAtEnd = 79
        try await database.updatePhoneWorkout(workout)
        #expect(try await database.unfinishedPhoneWorkouts().isEmpty)
        #expect(
            try await database.phoneWorkouts(in: day...day)
                == [StoredPhoneWorkout(workout: workout, endTime: start + 20, averageHeartRate: 101.5)])
    }

    @Test func resultsAreWorkedOutAgainOnlyWhenAFinishedWorkoutChanges() async throws {
        let database = try HelioDatabase()
        func hasResult() async throws -> Bool {
            let results: [CalendarDay: Int] = try await database.results(kind: "k", in: day...day, version: 1)
            return !results.isEmpty
        }
        try await database.saveResult(1, kind: "k", on: day, version: 1)
        var workout = PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: nil)
        try await database.startPhoneWorkout(workout)
        #expect(try await database.addHeartRate(readings(2), toPhoneWorkoutAt: start))
        #expect(try await hasResult())
        workout.endTime = start + 60
        try await database.updatePhoneWorkout(workout)
        #expect(try await !hasResult())

        try await database.saveResult(1, kind: "k", on: day, version: 1)
        try await database.deletePhoneWorkout(startingAt: start)
        #expect(try await !hasResult())
        #expect(try await database.contents().isEmpty)
    }

    @Test func aDeletedWorkoutTakesNoReadings() async throws {
        let database = try HelioDatabase()
        let workout = PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: nil)
        try await database.startPhoneWorkout(workout)
        try await database.eraseAllData()
        #expect(try await !database.addHeartRate(readings(2), toPhoneWorkoutAt: start))
        #expect(try await !database.updatePhoneWorkout(workout))
        #expect(try await database.contents().isEmpty)
    }

    @Test(.language(.polish)) func pausesInTheExport() async throws {
        let database = try HelioDatabase()
        let workout = PhoneWorkout(
            startTime: start, utcOffset: 3600, maximumHeartRate: 185, endTime: start + 100,
            pauses: [start + 5..<start + 9, start + 20..<start + 30], batteryAtStart: 80)
        try await database.startPhoneWorkout(workout)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try #require(try await database.exportCSV([.phoneWorkouts], to: folder).first)
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains(";60;;;;;;14;185;80;\r\n"))
    }
}
