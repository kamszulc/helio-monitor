import Testing

@testable import HelioAnalytics

@Suite struct SleepScoreTests {
    /// Asleep for `asleep` of 700 minutes, `awake` minutes awake in the middle.
    private func night(asleep: Int, awake: Int) -> Night {
        func stage(_ from: Int, _ to: Int, _ isAwake: Bool) -> SleepSession.Stage {
            .init(start: from * 60, end: to * 60, isAwake: isAwake)
        }
        return Night(
            NightInput(
                day: scoredDay,
                sleep: SleepSession(
                    start: 0, end: 700 * 60,
                    stages: [stage(0, 240, false), stage(240, 240 + awake, true), stage(240 + awake, 700, false)],
                    lightMinutes: asleep, deepMinutes: 0, remMinutes: 0)))
    }

    @Test func theStrapComesFirstWithOurPartsBesideIt() {
        let score = SleepScore(on: scoredDay, night: makeNight(asleep: 420, sleepScore: 91), need: 480)
        #expect(score.value == 91)
        #expect(score.source == .strap)
        #expect(score.duration == 76.5625)
        #expect(score.minutesAsleep == 420 && score.minutesNeeded == 480)
    }

    /// 7 of 8 hours give 76.5625, 75 minutes awake give 50: 0.7 x 76.5625 + 0.3 x 50 = 68.6.
    @Test func ownScoreByHand() {
        let score = SleepScore(on: scoredDay, night: night(asleep: 420, awake: 75), need: 480)
        #expect(score.value == 69)
        #expect(score.source == .own)
        #expect(score.continuity == 50)
        #expect(score.minutesAwake == 75)
    }

    @Test func limits() {
        #expect(SleepScore(on: scoredDay, night: night(asleep: 540, awake: 0), need: 480).value == 100)
        #expect(SleepScore(on: scoredDay, night: night(asleep: 1, awake: 240), need: 480).value == 0)
    }

    @Test func withoutDataThereIsAReason() {
        let none = SleepScore(on: scoredDay, night: nil, need: 480)
        #expect(none.value == nil && none.source == nil && none.withheld == .noNight)
        let unknown = Night(NightInput(day: scoredDay, sleep: SleepSession(start: 0, end: 3600)))
        #expect(SleepScore(on: scoredDay, night: unknown, need: 480).withheld == .unknownLength)
    }
}
