import Foundation
import GRDB
import HelioProtocol
import Testing

@testable import HelioStore

struct SyncTests {
    static let everyKind: [(HistoryType, HealthRecords)] = [
        (.activity, .activity([minute(midnight), minute(midnight + 60, heartRate: nil, steps: nil)])),
        (
            .activityExtended,
            .activityExtended([
                ActivityDetailMinute(
                    time: midnight, version: 1, rawDistanceType: 2, floors: nil, runDuration: 0, fatBurnDuration: 1,
                    standDuration: 2, walkDuration: 3, sitDuration: 4, steps: 5, calories: 6, distanceCentimetres: 700)
            ])
        ),
        (.sleep, .sleep([sleep(written: midnight, naps: 2)])),
        (.secondHeartRate, .heartRate([SecondHeartRate(time: midnight, heartRate: 61)])),
        (.hrvRMSSD, .hrvRMSSD([HRVSample(time: midnight, utcOffset: 3600, milliseconds: 42)])),
        (.hrvSDNN, .hrvSDNN([HRVSample(time: midnight, utcOffset: 3600, milliseconds: 51.25)])),
        (.restingHeartRate, .restingHeartRate([DailyHeartRate(time: midnight, utcOffset: 3600, heartRate: 50)])),
        (
            .restingHeartRateRealtime,
            .restingHeartRateRealtime([
                RealtimeRestingHeartRate(time: midnight, utcOffset: 3600, heartRate: nil, baseline: 51, rawLevel: 1)
            ])
        ),
        (.dailyMaxHeartRate, .dailyMaxHeartRate([DailyHeartRate(time: midnight, utcOffset: 3600, heartRate: 150)])),
        (
            .spo2Single,
            .spo2([SpO2Reading(time: midnight, percent: 97, isAutomatic: true, precedingSamples: [nil, 96, 97])])
        ),
        (.spo2Sleep, .sleepSpO2([SleepSpO2Sample(time: midnight, percent: 95, rawDuration: 30, rawDetails: [9, 8])])),
        (
            .stressAllDay,
            .stress([
                StressSample(time: midnight, stress: 20, isAllDay: false),
                StressSample(time: midnight, stress: 30, isAllDay: true),
            ])
        ),
        (
            .skinTemperature,
            .skinTemperature([SkinTemperatureMinute(time: midnight, skinCelsius: 34.56, ambientCelsius: nil)])
        ),
        (
            .sleepBreathRate,
            .breathRate([
                BreathRateSample(
                    time: midnight, utcOffset: 3600, breathsPerMinute: 14, rawSignalToNoise: 7, rawChannel: 1)
            ])
        ),
        (.pai, .pai([pai])),
    ]

    private static let pai = PAIRecord(
        time: midnight, version: 5, utcOffset: 3600, activityScores: [1.5, nil, 3], nextActivityScores: [],
        low: PAIRecord.Zone(pai: 1, minutes: 2, limit: 3), medium: PAIRecord.Zone(pai: 4, minutes: nil, limit: 6),
        high: PAIRecord.Zone(pai: nil, minutes: 8, limit: nil), daily: 10.5, total: nil, restingHeartRate: 50,
        maxHeartRate: 185, rawIndex: 1, rawType: 2, rawGender: nil, age: 40)

    @Test func everyKindComesBackAsItWasSaved() async throws {
        let database = try HelioDatabase()
        for (type, records) in Self.everyKind {
            try await database.save(parsed(records, next: midnight + 1), from: chunk(type), timeZone: warsaw)
            #expect(try await database.cursor(type) == midnight + 1)
            let stored: HealthRecords =
                switch records {
                case .activity: .activity(try await database.records(.activity, on: day))
                case .activityExtended: .activityExtended(try await database.records(.activityExtended, on: day))
                case .sleep: .sleep(try await database.sleep(in: day...day))
                case .heartRate: .heartRate(try await database.records(.heartRate, on: day))
                case .hrvRMSSD: .hrvRMSSD(try await database.records(.hrvRMSSD, on: day))
                case .hrvSDNN: .hrvSDNN(try await database.records(.hrvSDNN, on: day))
                case .restingHeartRate: .restingHeartRate(try await database.records(.restingHeartRate, on: day))
                case .restingHeartRateRealtime:
                    .restingHeartRateRealtime(try await database.records(.restingHeartRateRealtime, on: day))
                case .dailyMaxHeartRate: .dailyMaxHeartRate(try await database.records(.dailyMaxHeartRate, on: day))
                case .spo2: .spo2(try await database.records(.spo2, on: day))
                case .sleepSpO2: .sleepSpO2(try await database.records(.sleepSpO2, on: day))
                case .stress: .stress(try await database.records(.stress, on: day))
                case .skinTemperature: .skinTemperature(try await database.records(.skinTemperature, on: day))
                case .breathRate: .breathRate(try await database.records(.breathRate, on: day))
                case .pai: .pai(try await database.records(.pai, on: day))
                case .unreadable: records
                }
            #expect(stored == records)
        }
    }

    @Test func savingTheSameChunkAgainChangesNothing() async throws {
        let database = try HelioDatabase()
        func saveAll() async throws {
            for (type, records) in Self.everyKind {
                try await database.save(
                    parsed(records, next: midnight + 1, skipped: 1), from: chunk(type), timeZone: warsaw)
            }
            try await database.save(.success(workout(detail: detail())), nextCursor: midnight + 1)
            try await database.save(effect(endingAt: midnight + 37_000), nextCursor: midnight, timeZone: warsaw)
            try await database.save(
                [WorkoutRecovery(workoutStartTime: midnight + 36_000, heartRate: [120, nil, 110])],
                nextCursor: midnight, timeZone: warsaw)
        }
        try await saveAll()
        try await database.saveResult(71, kind: "recovery", on: day, version: 1)
        let before = try await database.contents()
        #expect(before.count == 24)
        try await saveAll()
        #expect(try await database.contents() == before)
    }

    @Test func failedTransactionKeepsRecordsAndCursorAsTheyWere() async throws {
        let database = try HelioDatabase()
        try await database.save(
            parsed(.activity([minute(midnight)]), next: midnight + 60), from: chunk(.activity), timeZone: warsaw)
        let before = try await database.contents()
        let next = parsed(
            .activity([minute(midnight + 60), minute(midnight + 120)]), next: midnight + 180)

        // Fails at the second record, then at the cursor after all records.
        let failures = [
            "BEFORE INSERT ON activity_minute WHEN NEW.time = \(midnight + 120)",
            "BEFORE UPDATE ON sync_state",
        ]
        for failure in failures {
            try await database.writer.write { db in
                try db.execute(sql: "CREATE TRIGGER broken \(failure) BEGIN SELECT RAISE(ABORT, 'broken'); END")
            }
            await #expect(throws: DatabaseError.self) {
                try await database.save(next, from: chunk(.activity), timeZone: warsaw)
            }
            #expect(try await database.contents() == before)
            try await database.writer.write { db in try db.execute(sql: "DROP TRIGGER broken") }
        }

        try await database.save(next, from: chunk(.activity), timeZone: warsaw)
        #expect(try await database.records(.activity, on: day).count == 3)
        #expect(try await database.cursor(.activity) == midnight + 180)
    }

    @Test func cancelledTaskSavesNothing() async throws {
        let database = try HelioDatabase()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await database.save(
                parsed(.activity([minute(midnight)]), next: midnight + 60), from: chunk(.activity), timeZone: warsaw)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await database.contents().isEmpty)
    }

    @Test func minuteFilledInLaterReplacesTheOldOne() async throws {
        let database = try HelioDatabase()
        for heartRate in [nil, 72] {
            try await database.save(
                parsed(.activity([minute(midnight, heartRate: heartRate)]), next: midnight + 60),
                from: chunk(.activity), timeZone: warsaw)
        }
        #expect(try await database.records(.activity, on: day) == [minute(midnight, heartRate: 72)])
    }

    @Test func emptyChunkMovesTheCursorAndNilLeavesIt() async throws {
        let database = try HelioDatabase()
        try await database.save(parsed(.stress([]), next: 1_800_000_000), from: chunk(.stressAllDay))
        try await database.save(parsed(.stress([]), next: nil), from: chunk(.stressAllDay))
        #expect(try await database.cursor(.stressAllDay) == 1_800_000_000)
        #expect(try await database.cursor(.stressSingle) == nil)
    }

    @Test func cursorNeverGoesBackUnlessReset() async throws {
        let database = try HelioDatabase()
        try await database.moveCursor(of: .workoutEffect, to: 200)
        try await database.moveCursor(of: .workoutEffect, to: 100)
        #expect(try await database.cursor(.workoutEffect) == 200)
        try await database.markSynced(.workoutEffect, at: Date(timeIntervalSince1970: 500))
        try await database.resetCursor(of: .workoutEffect)
        #expect(
            try await database.syncStates()[.workoutEffect]
                == SyncState(cursor: nil, lastSuccess: Date(timeIntervalSince1970: 500)))
        try await database.moveCursor(of: .workoutEffect, to: 100)
        #expect(try await database.cursor(.workoutEffect) == 100)
    }

    @Test func chunkThatWasNotUnderstoodIsKeptUntilItIs() async throws {
        let database = try HelioDatabase()
        let strange = chunk(.pai, payload: [9, 9, 9])
        let unreadable = UnreadableHistory(reason: .unsupportedVersion(9), chunk: strange)
        try await database.save(parsed(.unreadable(unreadable), next: nil), from: strange)
        #expect(try await database.unreadChunks() == [strange])
        #expect(try await database.cursor(.pai) == nil)
        try await database.save(parsed(.pai([]), next: midnight + 1), from: strange)
        #expect(try await database.unreadChunks().isEmpty)
    }

    @Test func newerSleepReplacesTheWholeDay() async throws {
        let database = try HelioDatabase()
        func save(_ record: SleepRecord) async throws -> SleepRecord? {
            try await database.save(
                parsed(.sleep([record]), next: record.time + 1), from: chunk(.sleep), timeZone: warsaw)
            return try await database.sleep(on: day)
        }
        let first = sleep(written: midnight + 100, naps: 2)
        #expect(try await save(first) == first)
        #expect(try await save(sleep(written: midnight + 50, score: 10)) == first, "older record is ignored")
        let sameTime = sleep(written: midnight + 100, naps: 1)
        #expect(try await save(sameTime) == sameTime)
        let withdrawn = sleep(written: midnight + 200, main: false)
        #expect(try await save(withdrawn) == withdrawn)
        #expect(try await database.contents()["sleep_stage"] == nil)
        #expect(try await database.sleep(on: CalendarDay(year: 2026, month: 12, day: 11)) == nil)
    }
}
