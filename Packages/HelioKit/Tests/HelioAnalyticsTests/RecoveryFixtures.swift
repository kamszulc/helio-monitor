import Foundation

@testable import HelioAnalytics

let scoredDay = DayNumber(year: 2026, month: 10, day: 16)

/// A synthetic night: 23:00 to 7:00 with 7.5 h asleep unless said otherwise. The defaults are the user's usual.
func makeNight(
    _ day: DayNumber = scoredDay, hrv: Double? = 50, heartRate: Double? = 55, restingHeartRate: Double? = nil,
    asleep: Int = 450, sleepScore: Int? = 80, skin: Double? = 34, breathing: Double? = 15, oxygen: Double? = 97
) -> Night {
    let start = day.rawValue * 86_400 - 3600
    func samples(_ value: Double?, _ count: Int, every step: Int) -> [Sample] {
        value.map { value in (0..<count).map { Sample(time: start + $0 * step, value: value) } } ?? []
    }
    var heart = samples(heartRate, 480, every: 60)
    if let restingHeartRate {
        // The lowest 30 minutes, an hour after falling asleep.
        for minute in 60..<90 { heart[minute] = Sample(time: start + minute * 60, value: restingHeartRate) }
    }
    return Night(
        NightInput(
            day: day,
            sleep: SleepSession(
                start: start, end: start + 480 * 60, lightMinutes: asleep, deepMinutes: 0, remMinutes: 0,
                awakeMinutes: 480 - asleep, score: sleepScore),
            heartRate: heart, rmssd: samples(hrv, 96, every: 300), skinTemperature: samples(skin, 480, every: 60),
            breathingRate: samples(breathing, 8, every: 3600), bloodOxygen: samples(oxygen, 8, every: 3600)))
}

/// Usual nights before `day`, the latest one the night before it.
func usualNights(_ count: Int, before day: DayNumber = scoredDay) -> [Night] {
    (0..<count).map { makeNight(day - $0 - 1) }
}

/// Resting 60, maximum 160: the share of the reserve is (heart rate - 60) / 100.
let simpleReserve = HeartRateReserve(resting: 60, maximum: MaximumHeartRate(tested: 160)!, sex: nil)!

/// A whole day at rest with one training: `minutes` minutes at each heart rate, from `start` minutes after midnight.
func makeLoad(_ day: DayNumber, start: Int = 18 * 60, _ training: [(heartRate: Double, minutes: Int)] = []) -> DailyLoad
{
    let midnight = day.rawValue * 86_400
    let effort = training.flatMap { Array(repeating: $0.heartRate, count: $0.minutes) }
    var heart = (0..<1440).map { Sample(time: midnight + $0 * 60, value: 60) }
    for (index, value) in effort.enumerated() {
        heart[start + index] = Sample(time: midnight + (start + index) * 60, value: value)
    }
    let workout = WorkoutInput(start: midnight + start * 60, end: midnight + (start + effort.count) * 60)
    return DailyLoad(
        DayInput(
            day: day, time: midnight..<midnight + 86_400, heartRate: heart, workouts: effort.isEmpty ? [] : [workout]),
        reserve: simpleReserve)!
}
