import Foundation
import HelioProtocol

/// One chunk read by the same parsers the app uses, reduced to what may be printed: counts and times.
struct ParsedChunk: Equatable {
    var recordTimes: [Int] = []
    /// Records in which the main measurement is there and possible.
    var withValue = 0
    var nextCursor: Int?
    var skipped = 0
    var droppedBytes = 0
    /// Why nothing could be read.
    var problem: String?

    init(_ chunk: HistoryChunk, timeZone: TimeZone = .current, now: Date) {
        let nextWorkout = chunk.cursorAfterWorkout
        var valueCount: Int?
        do {
            switch chunk.type {
            case .workoutSummary:
                nextCursor = nextWorkout
                recordTimes = [try WorkoutSummary(chunk).startTime]
            case .workoutDetail:
                nextCursor = nextWorkout
                recordTimes = try WorkoutDetail(chunk).heartRate.map { $0.time / 1000 }
            case .workoutEffect:
                nextCursor = nextWorkout
                recordTimes = [try WorkoutEffect(chunk).endTime]
            case .recoveryHeartRate:
                let (records, next) = try WorkoutRecovery.parse(chunk)
                nextCursor = next
                recordTimes = records.map(\.workoutStartTime)
            default:
                let parsed = HealthParser.parse(chunk, timeZone: timeZone, now: now)
                nextCursor = parsed.nextCursor
                skipped = parsed.skippedRecords
                droppedBytes = parsed.droppedBytes
                recordTimes = parsed.records.times
                valueCount = parsed.records.withValue
                if case .unreadable(let unreadable) = parsed.records { problem = "\(unreadable.reason)" }
            }
        } catch {
            problem = "\(error)"
        }
        withValue = valueCount ?? recordTimes.count
    }
}

extension HealthRecords {
    /// Nil where the parser leaves out records without the measurement anyway.
    var withValue: Int? {
        switch self {
        case .activity(let records): records.count { $0.heartRate != nil }
        case .activityExtended(let records): records.count { $0.steps != nil }
        case .sleep(let records): records.count { $0.mainSleep != nil }
        case .skinTemperature(let records): records.count { $0.skinCelsius != nil }
        case .pai(let records): records.count { $0.total != nil }
        default: nil
        }
    }

    var times: [Int] {
        switch self {
        case .activity(let records): records.map(\.time)
        case .activityExtended(let records): records.map(\.time)
        case .sleep(let records): records.map(\.time)
        case .heartRate(let records): records.map(\.time)
        case .hrvRMSSD(let records), .hrvSDNN(let records): records.map(\.time)
        case .restingHeartRate(let records), .dailyMaxHeartRate(let records): records.map(\.time)
        case .restingHeartRateRealtime(let records): records.map(\.time)
        case .spo2(let records): records.map(\.time)
        case .sleepSpO2(let records): records.map(\.time)
        case .stress(let records): records.map(\.time)
        case .skinTemperature(let records): records.map(\.time)
        case .breathRate(let records): records.map(\.time)
        case .pai(let records): records.map(\.time)
        case .unreadable: []
        }
    }
}

extension HistoryType {
    /// Every type the app reads, small ones first, so that a broken link costs little. Workout details (6) are
    /// fetched together with the summaries (5).
    static let readByTheApp: [HistoryType] = [
        .sleep, .restingHeartRate, .restingHeartRateRealtime, .dailyMaxHeartRate, .hrvRMSSD, .hrvSDNN,
        .sleepBreathRate, .spo2Single, .spo2Sleep, .stressSingle, .stressAllDay, .skinTemperature, .pai,
        .workoutSummary, .workoutEffect, .recoveryHeartRate, .activity, .activityExtended, .secondHeartRate,
        .secondHeartRateV2,
    ]

    var name: String {
        switch self {
        case .activity: "activity"
        case .workoutSummary: "workout summary"
        case .workoutDetail: "workout detail"
        case .pai: "PAI"
        case .stressSingle: "stress, single"
        case .stressAllDay: "stress, all day"
        case .spo2Single: "SpO2, single"
        case .spo2Sleep: "SpO2, sleep"
        case .skinTemperature: "skin temperature"
        case .sleepBreathRate: "breath rate"
        case .restingHeartRate: "resting HR"
        case .workoutEffect: "workout effect"
        case .dailyMaxHeartRate: "daily max HR"
        case .recoveryHeartRate: "recovery HR"
        case .sleep: "sleep"
        case .hrvRMSSD: "HRV RMSSD"
        case .secondHeartRate: "HR per second"
        case .hrvSDNN: "HRV SDNN"
        case .restingHeartRateRealtime: "resting HR, realtime"
        case .secondHeartRateV2: "HR per second v2"
        case .activityExtended: "activity, extended"
        default: "not known"
        }
    }
}
