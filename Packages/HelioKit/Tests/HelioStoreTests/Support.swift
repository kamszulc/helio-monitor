import Foundation
import GRDB
import HelioProtocol

@testable import HelioStore

let warsaw = TimeZone(identifier: "Europe/Warsaw")!
let tokyo = TimeZone(identifier: "Asia/Tokyo")!
let day = CalendarDay(year: 2026, month: 12, day: 10)
/// Local midnight of `day` in Warsaw (UTC+1).
let midnight = day.number * 86_400 - 3600

func chunk(_ type: HistoryType, at time: Int = midnight, payload: [UInt8] = [1, 2, 3]) -> HistoryChunk {
    HistoryChunk(type: type, firstRecordTime: HistoryTime(epochSeconds: time, timeZone: warsaw), payload: payload)
}

func parsed(_ records: HealthRecords, next: Int?, skipped: Int = 0) -> ParsedHistory {
    ParsedHistory(records: records, nextCursor: next, skippedRecords: skipped, droppedBytes: 0)
}

func minute(_ time: Int, heartRate: Int? = 60, steps: Int? = 5) -> ActivityMinute {
    ActivityMinute(
        time: time, rawMode: 0x50, intensity: nil, steps: steps, heartRate: heartRate, rawSleep: [1, 2, 3, 4])
}

func sleep(on day: CalendarDay = day, written: Int, score: Int? = 80, naps: Int = 0, main: Bool = true) -> SleepRecord {
    let end = day.number * 86_400 + 6 * 3600
    let mainSleep = SleepRecord.MainSleep(
        start: end - 7200, end: end, onBed: end - 7500, offBed: nil,
        stages: [
            SleepStage(kind: .light, start: end - 7200, end: end - 3600),
            SleepStage(kind: .deep, start: end - 3600, end: end),
        ],
        averageHeartRate: 52, score: score, remMinutes: nil, lightMinutes: 60, deepMinutes: 60, awakeMinutes: 0)
    return SleepRecord(
        time: written, day: day, belongTime: day.number * 86_400 - 3600, version: 1, mainSleep: main ? mainSleep : nil,
        naps: (0..<naps).map { index in
            let start = end + 20_000 + index * 3600
            return SleepRecord.Nap(
                stages: [SleepStage(kind: .rem, start: start, end: start + 1200)], start: start, end: start + 1200)
        })
}

func workout(
    at start: Int = midnight + 36_000, detail: WorkoutDetail? = nil, retry: Int? = nil, seconds: Int? = 1800
) -> StrapWorkout {
    StrapWorkout(
        summary: WorkoutSummary(
            startTime: start, utcOffset: 3600, sportType: 1, sportSubtype: nil, totalSeconds: seconds,
            exerciseSeconds: nil, calories: 200, averageHeartRate: 130, maximumHeartRate: 160, minimumHeartRate: 90,
            aerobicTrainingEffect: 2.5, anaerobicTrainingEffect: nil, trainingLoad: 40, vo2Max: nil, steps: nil),
        detail: detail, detailRetryCursor: retry)
}

func detail(at start: Int = midnight + 36_000) -> WorkoutDetail {
    WorkoutDetail(
        heartRate: (0..<100).map { WorkoutDetail.HeartRate(time: (start + $0) * 1000 + 7, bpm: 100 + $0) },
        events: [WorkoutDetail.Event(time: start * 1000, code: 3)])
}

func effect(endingAt end: Int) -> WorkoutEffect {
    WorkoutEffect(
        endTime: end, userMaximumHeartRate: 185, epoc: 30.5, vo2Max: nil, aerobicTrainingEffect: 2.5,
        anaerobicTrainingEffect: 0, recoveryMinutes: 600, weeklyTrainingLoad: 100, monthlyTrainingLoad: nil,
        optimalTrainingLoad: 80...160, lastValidVO2Max: nil)
}

extension HelioDatabase {
    /// Every row of every table, to compare whole states.
    func contents() async throws -> [String: [String]] {
        try await writer.read { db in
            var contents: [String: [String]] = [:]
            for table in try Schema.dataTables(db) {
                contents[table] = try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map(\.description)
            }
            return contents.filter { !$0.value.isEmpty }
        }
    }

    func cursor(_ type: HistoryType) async throws -> Int? { try await syncStates()[type]?.cursor }
}

/// A new empty folder, removed by the caller.
func temporaryFolder() -> URL {
    .temporaryDirectory.appending(path: "HelioStoreTests-\(UUID().uuidString)")
}
