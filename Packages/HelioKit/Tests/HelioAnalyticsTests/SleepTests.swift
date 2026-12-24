import Testing

@testable import HelioAnalytics

@Suite struct SleepTests {
    @Test func need() {
        #expect(SleepNeed.minutes(age: nil) == 480)
        #expect(SleepNeed.minutes(age: 64) == 480)
        #expect(SleepNeed.minutes(age: 65) == 450)
        #expect(SleepNeed.minutes(age: 70, chosen: 420) == 420)
        #expect(SleepNeed.minutes(age: 30, chosen: 419) == 480)
    }

    @Test func debtNeedsSevenOfFourteenNights() throws {
        let six = (0..<6).map { makeNight(scoredDay - $0, asleep: 420) }
        #expect(
            SleepDebt(on: scoredDay, nights: six + [makeNight(scoredDay - 14), makeNight(scoredDay + 1)], need: 480)
                == nil)
        // 60 min each night, old debt times 0.906.
        let debt = try #require(
            SleepDebt(on: scoredDay, nights: six + [makeNight(scoredDay - 13, asleep: 420)], need: 480))
        #expect(abs(debt.minutes - 318.47) < 0.01)
    }

    @Test func surplusRepaysAtMostTwoHoursAndNeverGoesBelowZero() throws {
        let short = (1...7).map { makeNight(scoredDay - $0, asleep: $0 == 1 ? 180 : 480) }
        let long = try #require(SleepDebt(on: scoredDay, nights: short + [makeNight(asleep: 480)], need: 300))
        #expect(abs(long.minutes) < 1e-9)
        let partly = try #require(SleepDebt(on: scoredDay, nights: short + [makeNight(asleep: 480)], need: 480))
        #expect(abs(partly.minutes - 300 * 0.906) < 1e-9)
        let repaid = try #require(
            SleepDebt(on: scoredDay, nights: short, naps: [scoredDay - 1: 300 + 200], need: 480))
        #expect(repaid.minutes == 0)
    }

    @Test func napsCountExceptThoseStillToCome() throws {
        let nights = (0..<7).map { makeNight(scoredDay - $0, asleep: $0 < 2 ? 420 : 480) }
        let debt = try #require(
            SleepDebt(on: scoredDay, nights: nights, naps: [scoredDay: 60, scoredDay - 1: 60], need: 480))
        #expect(debt.minutes == 60)
    }

    @Test func scoreComesFromTheStrapFirst() throws {
        #expect(makeNight(asleep: 240, sleepScore: 91).sleepScore(need: 480) == 91)
        #expect(makeNight(sleepScore: 0).strapSleepScore == nil)
        // No stages: duration alone.
        let score = try #require(makeNight(asleep: 420, sleepScore: nil).sleepScore(need: 480))
        #expect(abs(score - 76.5625) < 1e-9)
    }

    @Test(arguments: [(30, 100.0), (75, 85), (120, 70), (200, 70)])
    func continuity(awake: Int, expected: Double) throws {
        func stage(_ from: Int, _ to: Int, _ isAwake: Bool) -> SleepSession.Stage {
            .init(start: from * 60, end: to * 60, isAwake: isAwake)
        }
        let night = Night(
            NightInput(
                day: scoredDay,
                sleep: SleepSession(
                    start: 0, end: 700 * 60,
                    stages: [stage(0, 240, false), stage(240, 240 + awake, true), stage(240 + awake, 700, false)],
                    lightMinutes: 480, deepMinutes: 0, remMinutes: 0)))
        #expect(abs(try #require(night.sleepScore(need: 480)) - expected) < 1e-9)
    }
}
