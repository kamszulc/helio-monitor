import Foundation
import HelioAnalytics
import HelioProtocol
import HelioSync
import Testing

@testable import HelioDemo
@testable import HelioStore

/// Two years on one phone: longer than the strap remembers anything.
@Suite(.timeLimit(.minutes(5))) struct LongHistoryTests {
    @Test func twoYearsAreKeptAndReadWhole() async throws {
        let data = demo(.twoYears)
        let history = data.history
        let database = try await data.makeDatabase()
        let all = day(800)...day(0)

        // Every night and training that was recorded is there, of every part of the two years.
        let nights = try await database.nights(in: all)
        #expect(nights.count == history.sleep.count { $0.mainSleep != nil })
        #expect(nights.keys.contains { $0 < day(700) })
        #expect(try await database.workouts(in: all).count == history.workouts.count)
        #expect(try await database.firstDataDay() == day(730))
        // More than a calendar month without anything, and results before and after it.
        let empty = day(395)...day(335)
        #expect(try await database.nights(in: empty).isEmpty)
        #expect(try await database.workouts(in: empty).isEmpty)
        #expect(try await database.recoveries(in: day(700)...day(500)).values.contains { $0.score != nil })

        let metrics: [Metric] = [.heartRate, .steps, .stress, .restingHeartRate, .hrvSDNN]
        let together = try await database.dailySummaries(of: metrics, in: all)
        for metric in metrics {
            let alone = try await database.dailySummaries(of: metric, in: all)
            #expect(!alone.isEmpty && together[metric] == alone, "\(metric)")
        }

        // Another sync brings today's data; the strap no longer has the rest. Nothing older changes.
        let recoveries = try await database.recoveries(in: all)
        let trainings = try await database.strapTrainings(in: all)
        let noon = Int(morning.timeIntervalSince1970) + 3 * 3600
        try await database.save(
            ParsedHistory(
                records: .activity([
                    ActivityMinute(time: noon, rawMode: 1, intensity: 5, steps: 3, heartRate: 70, rawSleep: [])
                ]), nextCursor: noon + 60, skippedRecords: 0, droppedBytes: 0),
            from: HistoryChunk(
                type: .activity, firstRecordTime: HistoryTime(epochSeconds: noon, timeZone: warsaw), payload: []),
            timeZone: warsaw)
        try await database.updateDailyResults(now: morning.addingTimeInterval(4 * 3600), timeZone: warsaw)
        try await database.updateKinds(now: morning)
        #expect(try await database.nights(in: all) == nights)
        #expect(try await database.recoveries(in: day(800)...day(1)) == recoveries.filter { $0.key < day(0) })
        #expect(try await database.strapTrainings(in: all) == trainings)
    }

    @Test func aDatabaseWithoutDataHasNoFirstDay() async throws {
        #expect(try await HelioDatabase().firstDataDay() == nil)
    }
}
