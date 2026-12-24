import Foundation
import Testing

@testable import HelioAnalytics

/// 2026-10-16 00:00 UTC, a whole minute.
private let start = 1_792_108_800
private let day = DayNumber(year: 2026, month: 10, day: 16)

private func samples(_ values: [Double], from: Int = start, every step: Int = 60) -> [Sample] {
    values.enumerated().map { Sample(time: from + $0.offset * step, value: $0.element) }
}

private func repeated(_ value: Double, _ count: Int) -> [Double] { Array(repeating: value, count: count) }

private func stage(_ from: Int, _ to: Int, awake: Bool = false) -> SleepSession.Stage {
    .init(start: start + from * 60, end: start + to * 60, isAwake: awake)
}

/// Eight hours with 7 h of sleep, 480 minutes of heart rate and 6 RMSSD samples: a valid night.
private func night(
    sleep: SleepSession = SleepSession(
        start: start, end: start + 480 * 60, lightMinutes: 240, deepMinutes: 90, remMinutes: 90, awakeMinutes: 60),
    heartRate: [Sample] = samples(repeated(55, 480)),
    rmssd: [Sample] = samples([40, 50, 60, 40, 50, 60], every: 300),
    skin: [Sample] = [], breathing: [Sample] = [], oxygen: [Sample] = []
) -> Night {
    Night(
        NightInput(
            day: day, sleep: sleep, heartRate: heartRate, rmssd: rmssd, skinTemperature: skin,
            breathingRate: breathing, bloodOxygen: oxygen))
}

@Suite struct NightTests {
    @Test func fullNight() throws {
        let result = night(
            skin: samples(repeated(34, 15) + repeated(35, 15)), breathing: samples([14, 15, 16, 17]),
            oxygen: samples([95, 96, 97, 98, 99]))
        #expect(result.isValid)
        #expect(result.day == day)
        #expect(result.minutesAsleep == 420)
        #expect(result.rmssd == 50)
        #expect(abs(try #require(result.lnRMSSD) - 3.912023) < 1e-6)
        #expect(result.restingHeartRate == 55)
        #expect(result.sleepHeartRate == 55)
        #expect(result.skinTemperature == 34.5)
        #expect(result.breathingRate == 15.5)
        #expect(result.bloodOxygen == 97)
    }

    @Test func missingDataStaysMissing() {
        let result = night(
            sleep: SleepSession(start: start, end: start + 480 * 60), heartRate: [], rmssd: [],
            skin: samples(repeated(34, 29)), oxygen: samples(repeated(97, 4)))
        #expect(result.minutesAsleep == nil)
        #expect(result.minutesAwakeAfterOnset == nil)
        #expect(result.rmssd == nil)
        #expect(result.lnRMSSD == nil)
        #expect(result.restingHeartRate == nil)
        #expect(result.sleepHeartRate == nil)
        #expect(result.lowestHeartRateTime == nil)
        #expect(result.skinTemperature == nil)
        #expect(result.breathingRate == nil)
        #expect(result.bloodOxygen == nil)
        #expect(result.shortfalls == Set(Night.Shortfall.allCases))
    }

    @Test func onlySamplesDuringTheSleepCount() {
        let end = start + 480 * 60
        let result = night(
            rmssd: [Sample(time: start - 1, value: 100), Sample(time: start, value: 40)]
                + [Sample(time: end - 1, value: 60), Sample(time: end, value: 100)])
        #expect(result.rmssd == 50)
    }

    @Test func impossibleValuesAreIgnored() {
        let result = night(
            heartRate: samples([29, 221] + repeated(50, 100)), rmssd: samples([4.9, 5, 200, 200.1]))
        #expect(result.sleepHeartRate == 50)
        #expect(result.rmssd == 102.5)
        #expect(result.shortfalls == [.rmssd, .heartRate])
    }

    // MARK: Time asleep

    @Test func sleepWithoutStageTotalsIsLengthLessTimeAwake() {
        let end = start + 480 * 60
        #expect(night(sleep: SleepSession(start: start, end: end, awakeMinutes: 45)).minutesAsleep == 435)
        // No REM total: light and deep alone would lose it.
        let noREM = SleepSession(
            start: start, end: end, lightMinutes: 240, deepMinutes: 90, awakeMinutes: 60)
        #expect(night(sleep: noREM).minutesAsleep == 420)
        let stages = [stage(0, 100), stage(100, 130, awake: true), stage(130, 480)]
        #expect(night(sleep: SleepSession(start: start, end: end, stages: stages)).minutesAsleep == 450)
    }

    @Test(arguments: [0, 200])
    func unbelievableTotalsAreNotUsed(each: Int) {
        let sleep = SleepSession(
            start: start, end: start + 480 * 60, lightMinutes: each, deepMinutes: each, remMinutes: each,
            awakeMinutes: 30)
        #expect(night(sleep: sleep).minutesAsleep == 450)
    }

    @Test func timeAwakeCountsOnlyBetweenSleepStages() {
        let stages = [
            stage(0, 20, awake: true), stage(20, 200), stage(200, 215, awake: true), stage(215, 460),
            stage(460, 480, awake: true),
        ]
        let sleep = SleepSession(start: start, end: start + 480 * 60, stages: stages)
        #expect(night(sleep: sleep).minutesAwakeAfterOnset == 15)
    }

    // MARK: Heart rate

    @Test func restingHeartRateIsTheLowestHalfHour() {
        // The lowest 30 minutes: 10 at 48 and 20 at 51. The lowest 10 minutes start at minute 200.
        let values = repeated(60, 200) + repeated(48, 10) + repeated(51, 20) + repeated(60, 250)
        let result = night(heartRate: samples(values).reversed())
        #expect(result.restingHeartRate == 50)
        #expect(result.lowestHeartRateTime == start + 205 * 60)
        // (450 * 60 + 10 * 48 + 20 * 51) / 480
        #expect(result.sleepHeartRate == 59.375)
    }

    @Test func halfHourNeedsTwentyMinutesOfData() {
        #expect(night(heartRate: samples(repeated(50, 19))).restingHeartRate == nil)
        #expect(night(heartRate: samples(repeated(50, 20))).restingHeartRate == 50)
        // Too few low minutes in a gap must not win.
        let sparse = samples(repeated(40, 5), from: start + 240 * 60)
        #expect(night(heartRate: samples(repeated(60, 180)) + sparse).restingHeartRate == 60)
    }

    @Test func lowestTimeNeedsSevenMinutesOfData() {
        #expect(night(heartRate: samples(repeated(50, 6))).lowestHeartRateTime == nil)
        #expect(night(heartRate: samples(repeated(50, 7))).lowestHeartRateTime == start + 5 * 60)
    }

    @Test func halfHourMustFitInTheSleep() {
        let short = SleepSession(start: start, end: start + 29 * 60, awakeMinutes: 0)
        #expect(night(sleep: short).restingHeartRate == nil)
        let backwards = SleepSession(start: start, end: start - 60, awakeMinutes: 0)
        #expect(night(sleep: backwards).restingHeartRate == nil)
        #expect(night(sleep: backwards).minutesAsleep == nil)
    }

    @Test func heartRateEverySecondIsAveragedPerMinute() {
        // One minute of 60 samples at 80 weighs as much as one sample at 50.
        let result = night(heartRate: samples(repeated(80, 60), every: 1) + [Sample(time: start + 60, value: 50)])
        #expect(result.sleepHeartRate == 65)
        // 7200 samples are 120 minutes, 7140 are 119.
        #expect(night(heartRate: samples(repeated(55, 7200), every: 1)).isValid)
        #expect(night(heartRate: samples(repeated(55, 7140), every: 1)).shortfalls == [.heartRate])
    }

    // MARK: Validity

    @Test func limitsOfAValidNight() {
        func asleep(_ minutes: Int) -> SleepSession {
            SleepSession(start: start, end: start + 480 * 60, awakeMinutes: 480 - minutes)
        }
        #expect(night(sleep: asleep(180)).isValid)
        #expect(night(sleep: asleep(179)).shortfalls == [.sleep])
        #expect(night(rmssd: samples(repeated(50, 6))).isValid)
        #expect(night(rmssd: samples(repeated(50, 5))).shortfalls == [.rmssd])
        #expect(night(heartRate: samples(repeated(55, 120))).isValid)
        #expect(night(heartRate: samples(repeated(55, 119))).shortfalls == [.heartRate])
    }

    // MARK: Clock change

    /// Warsaw, 23:00 to 07:00 on the clock: 7 hours in spring, 9 in autumn.
    @Test(arguments: [("2027-03-27T22:00:00Z", 420), ("2026-10-24T21:00:00Z", 540)])
    func clockChangeUsesRealTime(from: String, length: Int) throws {
        let start = Int(try Date(from, strategy: .iso8601).timeIntervalSince1970)
        let zone = try #require(TimeZone(identifier: "Europe/Warsaw"))
        let end = start + length * 60
        let shift =
            zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(end)))
            - zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(start)))
        #expect(length * 60 + shift == 8 * 3600)

        let result = night(
            sleep: SleepSession(start: start, end: end, awakeMinutes: 20),
            heartRate: samples(repeated(60, length - 30) + repeated(50, 30), from: start),
            rmssd: samples(repeated(50, 6), from: start))
        #expect(result.minutesAsleep == length - 20)
        #expect(result.restingHeartRate == 50)
        #expect(result.isValid)
    }
}
