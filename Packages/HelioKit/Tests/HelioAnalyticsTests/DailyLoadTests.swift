import Testing

@testable import HelioAnalytics

private let today = DayNumber(year: 2027, month: 4, day: 10)
private let midnight = today.rawValue * 86_400

/// `count` minutes from `start`, in minutes after midnight.
private func minutes(_ start: Int, _ count: Int, _ value: Double) -> [Sample] {
    (start..<start + count).map { Sample(time: midnight + $0 * 60, value: value) }
}

private func span(_ start: Int, _ end: Int) -> Range<Int> { midnight + start * 60..<midnight + end * 60 }

private func workout(_ start: Int, _ end: Int, pauses: [Range<Int>] = [], heartRate: [Sample] = []) -> WorkoutInput {
    WorkoutInput(start: midnight + start * 60, end: midnight + end * 60, pauses: pauses, heartRate: heartRate)
}

@Suite struct DailyLoadTests {
    /// Resting 60, maximum 160: the share of the reserve is (heart rate - 60) / 100.
    private let reserve: HeartRateReserve

    init() throws {
        let maximum = try #require(MaximumHeartRate(tested: 160))
        reserve = try #require(HeartRateReserve(resting: 60, maximum: maximum, sex: nil))
    }

    private func load(
        _ heartRate: [Sample], steps: [Sample] = [], asleep: [Range<Int>] = [], workouts: [WorkoutInput] = []
    ) -> DailyLoad? {
        DailyLoad(
            DayInput(
                day: today, time: span(0, 1440), heartRate: heartRate, steps: steps, asleep: asleep,
                workouts: workouts), reserve: reserve)
    }

    /// How many minutes at `heartRate` the load is made of.
    private func count(_ load: Double?, at heartRate: Double) -> Double? {
        load.map { ($0 / reserve.trimpPerMinute(at: heartRate) * 1000).rounded() / 1000 }
    }

    @Test(arguments: [(0.0, 0.0), (50, 5.1), (100, 9.0), (180, 13.3), (360, 18.2)])
    func strainTable(trimp: Double, expected: Double) {
        #expect(abs(DailyLoad.strain(trimp: trimp) - expected) < 0.05)
    }

    @Test func anHourOfWorkout() throws {
        let load = try #require(
            load(minutes(0, 1440, 60), workouts: [workout(600, 660, heartRate: minutes(600, 60, 120))]))
        #expect(abs(load.workouts - 72.91) < 0.01)
        #expect(load.everyday == 0)
        #expect(load.total == load.workouts)
        // 21 x (1 - e^(-72.91 / 180)).
        #expect(abs(load.strain - 6.99) < 0.01)
        #expect(load.heartRateMinutes == 1440)
        #expect(load.missingWorkoutMinutes == 0)
    }

    @Test func easyWorkoutMinutesCountToo() {
        #expect(count(load(minutes(600, 30, 70), workouts: [workout(600, 630)])?.workouts, at: 70) == 30)
    }

    @Test func workoutsPreferTheirOwnRecording() {
        let own = workout(600, 610, heartRate: minutes(595, 10, 130))
        let load = load(minutes(0, 1440, 100), workouts: [own])
        #expect(load.map { abs($0.workouts - 5 * (trimp(130) + trimp(100))) < 1e-9 } == true)
    }

    @Test func overlappingWorkoutsCountOnce() {
        let phone = workout(600, 630, heartRate: minutes(600, 30, 120))
        let strap = workout(610, 640, heartRate: minutes(610, 30, 120))
        #expect(count(load([], workouts: [phone, strap])?.total, at: 120) == 40)
    }

    @Test func pausesDoNotCount() {
        let paused = workout(600, 630, pauses: [span(610, 620)])
        let strap = workout(600, 630)
        let day = load(minutes(600, 30, 120), steps: minutes(600, 30, 100), workouts: [paused, strap])
        #expect(count(day?.workouts, at: 120) == 20)
        #expect(day?.everyday == 0)
    }

    @Test func missingWorkoutMinutesAreReported() {
        let day = load(minutes(0, 480, 60), workouts: [workout(600, 660, heartRate: minutes(600, 20, 120))])
        #expect(day?.missingWorkoutMinutes == 40)
        #expect(count(day?.workouts, at: 120) == 20)
    }

    @Test func onlyThisDayCounts() {
        let late = workout(1430, 1450, heartRate: minutes(1430, 20, 120))
        #expect(count(load(minutes(-60, 60, 120), workouts: [late])?.total, at: 120) == 10)
        #expect(load(minutes(-60, 60, 120) + minutes(1440, 60, 120)) == nil)
    }

    @Test func everydayEffortNeedsSteps() {
        // Nine minutes, too few for a sustained run. The first two wait for a third.
        #expect(count(load(minutes(600, 9, 95), steps: minutes(600, 9, 1))?.everyday, at: 95) == 7)
        #expect(load(minutes(600, 9, 95), steps: minutes(600, 9, 0))?.everyday == 0)
        #expect(load(minutes(600, 9, 95))?.everyday == 0)
        #expect(load(minutes(600, 9, 94), steps: minutes(600, 9, 59))?.everyday == 0)
    }

    @Test func walkingCountsFromTwentyPercent() {
        #expect(count(load(minutes(600, 30, 80), steps: minutes(600, 30, 60))?.everyday, at: 80) == 28)
        #expect(load(minutes(600, 30, 80), steps: minutes(600, 30, 59))?.everyday == 0)
        #expect(load(minutes(600, 30, 79), steps: minutes(600, 30, 100))?.everyday == 0)
    }

    @Test func threeOfTheLastFiveMinutes() {
        // With 0, 1 and 4 only the last one has three. For minute 5, minute 0 is too long ago.
        func day(_ passing: [Int]) -> DailyLoad? {
            load(minutes(600, 10, 80), steps: passing.flatMap { minutes(600 + $0, 1, 100) })
        }
        #expect(count(day([0, 1, 4])?.everyday, at: 80) == 1)
        #expect(day([0, 1, 5])?.everyday == 0)
    }

    @Test func sustainedEffortNeedsNoSteps() {
        #expect(count(load(minutes(600, 10, 90))?.everyday, at: 90) == 10)
        #expect(count(load(minutes(600, 25, 90))?.everyday, at: 90) == 25)
        #expect(load(minutes(600, 9, 90))?.everyday == 0)
        #expect(load(minutes(600, 30, 89))?.everyday == 0)
        // Steps do not make a minute count twice.
        #expect(count(load(minutes(600, 10, 100), steps: minutes(600, 10, 100))?.everyday, at: 100) == 10)
    }

    @Test func aGapEndsASustainedRun() {
        #expect(load(minutes(600, 9, 90) + minutes(610, 9, 90))?.everyday == 0)
    }

    @Test func sleepIsNotEffort() {
        let day = load(minutes(0, 60, 100), steps: minutes(0, 60, 100), asleep: [span(0, 60)])
        #expect(day?.everyday == 0)
        #expect(day?.heartRateMinutes == 60)
    }

    @Test func settlingAfterAWorkoutIsNotEffort() {
        let after = workout(600, 610)
        #expect(load(minutes(610, 29, 90), workouts: [after])?.everyday == 0)
        #expect(count(load(minutes(610, 30, 90), workouts: [after])?.everyday, at: 90) == 10)
        #expect(count(load(minutes(610, 5, 90), steps: minutes(610, 5, 80), workouts: [after])?.everyday, at: 90) == 3)
    }

    @Test func aDayWithoutTheStrapIsNoData() {
        #expect(load([]) == nil)
        #expect(load(minutes(0, 600, 0)) == nil)
        #expect(load([], workouts: [workout(600, 660)]) == nil)
    }

    @Test func wornFromEightHours() {
        #expect(load(minutes(0, 479, 60))?.isWorn == false)
        #expect(load(minutes(0, 480, 60))?.isWorn == true)
        #expect(load(minutes(0, 480, 60))?.total == 0)
        #expect(load(minutes(600, 30, 120), workouts: [workout(600, 630)])?.isWorn == true)
        #expect(load(minutes(0, 60, 60), workouts: [workout(600, 630)])?.isWorn == false)
    }

    @Test func secondsAreAveragedPerMinute() {
        let dense = (0..<600).map { Sample(time: midnight + 36_000 + $0, value: $0.isMultiple(of: 2) ? 110 : 130) }
        #expect(count(load([], workouts: [workout(600, 610, heartRate: dense)])?.total, at: 120) == 10)
    }

    private func trimp(_ heartRate: Double) -> Double { reserve.trimpPerMinute(at: heartRate) }
}

@Suite struct TrainingFormTests {
    private let reserve: HeartRateReserve

    init() throws {
        let maximum = try #require(MaximumHeartRate(tested: 160))
        reserve = try #require(HeartRateReserve(resting: 60, maximum: maximum, sex: nil))
    }

    /// A day of `minutes` workout minutes at 120, or of 60 idle minutes when it should not count as worn.
    private func load(_ day: DayNumber, minutes count: Int, isWorn: Bool = true) throws -> DailyLoad {
        let start = day.rawValue * 86_400
        let samples = (0..<(isWorn ? 480 : 60)).map { Sample(time: start + $0 * 60, value: $0 < count ? 120 : 60) }
        return try #require(
            DailyLoad(
                DayInput(
                    day: day, time: start..<start + 86_400, heartRate: samples,
                    workouts: isWorn && count > 0 ? [WorkoutInput(start: start, end: start + count * 60)] : []),
                reserve: reserve))
    }

    @Test func aSteadyLoadGivesNoForm() throws {
        let loads = try (1...10).map { try load(today - $0, minutes: 40) }
        let form = try #require(TrainingForm(before: today, loads: loads))
        #expect(abs(form.fitness - loads[0].total) < 1e-9)
        #expect(abs(form.form) < 1e-9)
    }

    /// Seven days of 40 minutes, then one of 96: fitness moves by 2.353 % and fatigue by 13.312 % of the difference.
    @Test func aHardDayByHand() throws {
        var loads = try (2...8).map { try load(today - $0, minutes: 40) }
        loads.insert(try load(today - 1, minutes: 96), at: 3)
        let minute = reserve.trimpPerMinute(at: 120)
        let form = try #require(TrainingForm(before: today, loads: loads))
        #expect(abs(form.fitness / minute - (40 + 56 * 0.0235283)) < 1e-4)
        #expect(abs(form.fatigue / minute - (40 + 56 * 0.1331221)) < 1e-4)
        #expect(abs(form.form / minute + 6.13725) < 1e-4)
        // The morning before it is not touched by that day.
        #expect(try #require(TrainingForm(before: today - 1, loads: loads)).form.magnitude < 1e-9)
    }

    @Test func needsSevenWornDays() throws {
        var loads = try (1...6).map { try load(today - $0, minutes: 40) }
        loads.append(try load(today, minutes: 40))
        loads.append(try load(today - 8, minutes: 0, isWorn: false))
        #expect(TrainingForm(before: today, loads: loads) == nil)
        #expect(TrainingForm(before: today + 1, loads: loads) != nil)
    }

    @Test func aDayWithoutTheStrapHoldsButADayOfRestLowers() throws {
        let week = try (2...8).map { try load(today - $0, minutes: 40) }
        let usual = try #require(TrainingForm(before: today, loads: week))
        let unworn = try week + [load(today - 1, minutes: 0, isWorn: false)]
        #expect(TrainingForm(before: today, loads: unworn) == usual)
        let rest = try #require(TrainingForm(before: today, loads: try week + [load(today - 1, minutes: 0)]))
        #expect(rest.fitness < usual.fitness)
        #expect(rest.form > 0)
    }

    @Test func looksBackNinetyDays() throws {
        let recent = try (84...90).map { try load(today - $0, minutes: 40) }
        let old = try load(today - 91, minutes: 400)
        #expect(TrainingForm(before: today, loads: recent + [old]) == TrainingForm(before: today, loads: recent))
        #expect(TrainingForm(before: today + 1, loads: recent) == nil)
    }
}
