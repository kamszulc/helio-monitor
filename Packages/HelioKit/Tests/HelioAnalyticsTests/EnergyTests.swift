import Foundation
import Testing

@testable import HelioAnalytics

private let midnight = scoredDay.rawValue * 86_400
private let firstMinute = midnight / 60

/// Resting 60, maximum 160, see `simpleReserve`.
private func minutes(_ start: Int, _ count: Int, _ value: Double) -> [Sample] {
    (start..<start + count).map { Sample(time: midnight + $0 * 60, value: value) }
}

private func calculate(
    _ heartRate: [Sample], steps: [Sample] = [], stress: [Sample] = [], sleeps: [EnergySleep] = [],
    workouts: [WorkoutInput] = [], calmStress: [[Int]] = [], from level: Double? = 80, start: Int = 0,
    change: (inout EnergyState) -> Void = { _ in }
) -> (energy: Energy, state: EnergyState?, calmStress: [Int]) {
    var state = level.map { EnergyState(nextMinute: firstMinute + start, level: $0, hasSlept: true) }
    if var changed = state {
        change(&changed)
        state = changed
    }
    return Energy.calculate(
        EnergyInput(
            day: DayInput(
                day: scoredDay, time: midnight..<midnight + 86_400, heartRate: heartRate, steps: steps,
                workouts: workouts),
            stress: stress, sleeps: sleeps, reserve: simpleReserve, calmStress: calmStress), after: state)
}

private func sleep(
    _ start: Int, _ count: Int, _ kind: EnergySleep.Kind = .deep, resting: Double? = nil, hrv: Int? = nil,
    isAlert: Bool = false
) -> EnergySleep {
    EnergySleep(
        stages: [.init(kind: kind, start: midnight + start * 60, end: midnight + (start + count) * 60)], isMain: true,
        restingHeartRate: resting, hrvScore: hrv, isAlert: isAlert)
}

private func isClose(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.01 } ?? false }

@Suite struct EnergyTests {
    /// Each minute takes 0.0005 of what is there: 80 x 0.9995^60 = 77.64.
    @Test func restByHand() {
        let result = calculate(minutes(0, 60, 62))
        #expect(isClose(result.state?.level, 77.64))
        #expect(result.energy.latest == 78 && result.energy.latestTime == midnight + 3600)
        #expect(result.energy.highest == 80 && result.energy.lowest == 78)
        #expect(result.energy.course?.values.count == 12)
        #expect(result.energy.course?.values.last == 77.6)
        #expect(result.energy.atWake == nil)
        #expect(isClose(result.energy.drained.living, 2.36))
    }

    /// 30 minutes at 60% of the reserve: 1.2152 TRIMP each, so 0.04 + 0.32 x 1.2152 = 0.4289 points.
    @Test func exerciseByHand() {
        let start = midnight
        let result = calculate(minutes(0, 30, 120), workouts: [WorkoutInput(start: start, end: start + 1800)])
        #expect(isClose(result.state?.level, 80 - 12.87))
        #expect(isClose(result.energy.drained.living, 1.2))
        #expect(isClose(result.energy.drained.exercise, 11.67))
        // The same effort without a workout, told by steps or by its length.
        #expect(calculate(minutes(0, 30, 120)).state?.level == result.state?.level)
        #expect(calculate(minutes(0, 9, 120), steps: minutes(0, 9, 5)).energy.drained.exercise > 3)
        #expect(calculate(minutes(0, 9, 120)).energy.drained.exercise == 0)
    }

    /// 100 minutes of deep sleep at 5 bpm above resting win 0.6% of the room each: 100 - 50 x 0.994^100 = 72.61.
    @Test func sleepByHand() {
        let result = calculate(minutes(0, 100, 65), sleeps: [sleep(0, 100, resting: 60, hrv: 80)], from: 50)
        #expect(isClose(result.state?.level, 72.61))
        #expect(result.energy.atWake == 73)
        #expect(isClose(result.energy.recharged, 22.61))
        #expect(result.state?.wakeLevels.count == 1)
        func level(_ sleep: EnergySleep) -> Double {
            calculate(minutes(0, 100, 65), sleeps: [sleep], from: 50).state?.level ?? 0
        }
        #expect(level(sleep(0, 100, .light)) < level(sleep(0, 100)))
        #expect(level(sleep(0, 100, .awake)) < 53)
        #expect(level(sleep(0, 100, hrv: 20)) < level(sleep(0, 100, hrv: 80)))
        #expect(level(sleep(0, 100, isAlert: true)) < level(sleep(0, 100)))
    }

    /// 20 above the usual threshold: 0.04 + 0.007 x 20 = 0.18 points from the third minute on.
    @Test func stressByHand() {
        let stress = stride(from: 0, to: 30, by: 5).map { Sample(time: midnight + $0 * 60, value: 80) }
        let result = calculate(minutes(0, 30, 62), stress: stress)
        #expect(isClose(result.energy.drained.stress, 28 * 0.14))
        #expect(isClose(result.state?.level, 80 - 0.08 - 28 * 0.18))
        #expect(result.energy.stressThreshold == 60 && !result.energy.isThresholdPersonal)
        #expect(result.calmStress == Array(repeating: 80, count: 6))
        // Readings after a workout show the workout.
        let workout = WorkoutInput(start: midnight - 1800, end: midnight, aerobicEffect: 3)
        let after = calculate(minutes(0, 30, 62), stress: stress, workouts: [workout])
        #expect(after.energy.drained.stress == 0 && after.calmStress.isEmpty)
    }

    @Test func thresholdFromCalmReadings() {
        let calm = Array(repeating: Array(repeating: 48, count: 20), count: 3)
        #expect(calculate(minutes(0, 5, 62), calmStress: calm).energy.stressThreshold == 58)
        #expect(calculate(minutes(0, 5, 62), calmStress: calm).energy.isThresholdPersonal)
        #expect(calculate(minutes(0, 5, 62), calmStress: Array(calm.prefix(2))).energy.stressThreshold == 60)
        let low = Array(repeating: Array(repeating: 20, count: 20), count: 3)
        #expect(calculate(minutes(0, 5, 62), calmStress: low).energy.stressThreshold == 50)
    }

    @Test func neverBelow0OrAbove100() {
        let spent = calculate(minutes(0, 200, 160))
        #expect(spent.energy.lowest == 0 && spent.energy.latest == 0)
        #expect(isClose(spent.energy.drained.total, 80))
        let full = calculate(minutes(0, 600, 60), sleeps: [sleep(0, 600, resting: 60, hrv: 100)], from: 99.9)
        #expect(full.energy.highest == 100)
        #expect(full.state?.level ?? 101 <= 100)
    }

    @Test func pointsAddUp() {
        let stress = stride(from: 0, to: 1440, by: 5).map { Sample(time: midnight + $0 * 60, value: Double($0 % 90)) }
        let result = calculate(
            minutes(0, 480, 58) + minutes(480, 500, 75) + minutes(980, 40, 140) + minutes(1020, 400, 72),
            steps: minutes(700, 30, 100), stress: stress, sleeps: [sleep(0, 480, resting: 56)], from: 40)
        #expect(
            isClose(result.state?.level, 40 + result.energy.recharged - result.energy.drained.total))
        #expect(result.energy.drained.exercise > 5 && result.energy.drained.stress > 1)
    }

    @Test func aShortGapHoldsAndALongOneCosts() {
        let short = calculate(minutes(0, 10, 62) + minutes(19, 1, 62))
        #expect(isClose(short.state?.level, 80 * pow(0.9995, 11)))
        // 100 minutes at 0.0482.
        let long = calculate(minutes(0, 10, 62) + minutes(110, 1, 62))
        #expect(isClose(long.state?.level, (80 * pow(0.9995, 10) - 4.82) * 0.9995))
    }

    @Test func aLongDayWithoutTheStrapWaitsForTheNextSleep() {
        let result = calculate(minutes(480, 10, 62) + minutes(1000, 100, 62), start: 480)
        #expect(result.energy.latest == nil && result.energy.latestTime == nil)
        #expect(result.energy.highest == 80)
        #expect(result.energy.withheld == nil)
        #expect(result.energy.course?.values.last == .some(nil))
        let slept = calculate(
            minutes(480, 10, 62) + minutes(1000, 100, 62), sleeps: [sleep(1100, 100)], start: 480)
        #expect(isClose(slept.state?.level, 100 - 50 * pow(0.994, 100)))
    }

    @Test func aNightWithoutTheStrapStartsFromTheUsualMorning() {
        let morning = calculate(minutes(420, 1, 62), start: -120) { $0.wakeLevels = [70, 90, 88] }
        #expect(isClose(morning.state?.level, 88 * 0.9995))
        #expect(morning.energy.isEstimated && morning.energy.atWake == nil)
        #expect(calculate(minutes(420, 1, 62), start: -120).energy.latest == 80)
        // On again only in the evening, or after many days.
        #expect(calculate(minutes(1200, 1, 62), start: -120).energy.latest == nil)
        #expect(calculate(minutes(420, 1, 62), start: -20 * 1440).energy.isEstimated)
    }

    @Test func beforeTheFirstSleepThereIsNoValue() {
        let first = calculate(minutes(600, 300, 62), from: nil)
        #expect(first.energy.withheld == .noSleepYet)
        #expect(first.energy.latest == nil && first.energy.highest == nil && first.energy.course == nil)
        #expect(first.energy.drained.total == 0)
        let none = calculate([])
        #expect(none.energy.withheld == .notWorn)
        #expect(none.state?.level == 80)
    }

    @Test func twoHalvesGiveTheSameAsTheWholeDay() {
        let heartRate = minutes(0, 480, 58) + minutes(480, 960, 80)
        let night = [sleep(0, 480, resting: 56)]
        let whole = calculate(heartRate, sleeps: night)
        let half = calculate(Array(heartRate.prefix(700)), sleeps: night)
        let rest = Energy.calculate(
            EnergyInput(
                day: DayInput(day: scoredDay, time: midnight..<midnight + 86_400, heartRate: heartRate), stress: [],
                sleeps: night, reserve: simpleReserve, calmStress: []), after: half.state)
        #expect(isClose(rest.state?.level, whole.state?.level ?? -1))
    }
}
