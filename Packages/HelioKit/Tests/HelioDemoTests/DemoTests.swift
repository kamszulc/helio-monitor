import Foundation
import HelioAnalytics
import HelioProtocol
import HelioStore
import HelioSync
import Testing

@testable import HelioDemo

@Suite struct Determinism {
    @Test(arguments: DemoScenario.allCases)
    func sameSeedGivesSameData(scenario: DemoScenario) {
        let history = demo(scenario).history
        #expect(history == demo(scenario).history)
        #expect(!history.activity.isEmpty)
        #expect(history != demo(scenario, seed: 19).history)
    }

    /// Pins the generator itself, so data cannot change between versions without anyone noticing.
    @Test func generatorIsPinned() {
        var random = DemoRandom(seed: 18, stream: .night, index: 0)
        let values = (0..<3).map { _ in random.next() }
        #expect(values == [0x901D_68A4_7412_B9B6, 0xA0CE_F86E_9E9D_4374, 0xF24F_27CA_75A7_9A7C])
    }

    @Test func aScenarioLooksTheSameOnAnotherDay() {
        let week = 7 * 86_400
        let first = demo(.goodNight).history
        let second = demo(.goodNight, now: morning.addingTimeInterval(TimeInterval(week))).history
        #expect(first.sleep.last?.mainSleep?.score == second.sleep.last?.mainSleep?.score)
        #expect(first.activity.suffix(5000).map(\.heartRate) == second.activity.suffix(5000).map(\.heartRate))
        #expect(first.lastSync + week == second.lastSync)
    }

    @Test func databasesOfTheSameDataAreEqual() async throws {
        let days = day(9)...day(0)
        let first = try await demo(.fiveNights).makeDatabase()
        let second = try await demo(.fiveNights).makeDatabase()
        #expect(try await first.sleep(in: days) == second.sleep(in: days))
        #expect(try await first.recoveries(in: days) == second.recoveries(in: days))
        #expect(try await first.workouts(in: days) == second.workouts(in: days))
        let summaries = try await first.dailySummaries(of: .heartRate, in: days)
        #expect(!summaries.isEmpty)
        #expect(try await second.dailySummaries(of: .heartRate, in: days) == summaries)
    }
}

@Suite struct Records {
    @Test(arguments: DemoScenario.allCases)
    func recordsAreBelievableAndInOrder(scenario: DemoScenario) {
        let history = demo(scenario).history
        func isSorted(_ times: [Int]) -> Bool { zip(times, times.dropFirst()).allSatisfy { $0 < $1 } }
        #expect(isSorted(history.activity.map(\.time)))
        #expect(isSorted(history.skinTemperature.map(\.time)))
        #expect(isSorted(history.dailyMaxHeartRate.map(\.time)))
        #expect(history.activity.allSatisfy { $0.time < history.lastSync })
        #expect(history.sleep.allSatisfy { $0.time <= history.lastSync })
        // A missing value is nil; a pulse or stress of 0 does not exist.
        #expect(history.activity.compactMap(\.heartRate).allSatisfy { (40...195).contains($0) })
        #expect(history.stress.allSatisfy { (1...100).contains($0.stress) })
        #expect(history.sleepSpO2.allSatisfy { (90...100).contains($0.percent) })
        for main in history.sleep.compactMap(\.mainSleep) {
            #expect(main.stages.count <= 50)
            #expect(main.stages.first?.start == main.start && main.stages.last?.end == main.end)
            #expect(zip(main.stages, main.stages.dropFirst()).allSatisfy { $0.end == $1.start })
        }
    }

    @Test func longHistoryHasDaysWithoutAnyData() {
        let days = Set(demo(.goodNight).history.sleep.map(\.day))
        #expect(!days.contains(day(5)))
        #expect(!days.contains(day(55)))
        #expect(days.count > 110)
    }

    /// The clocks go back on 2026-10-25, inside the history.
    @Test func nightsFollowTheLocalClock() {
        for record in demo(.goodNight).history.sleep {
            guard let main = record.mainSleep else { continue }
            #expect(CalendarDay(epochSeconds: main.end, timeZone: warsaw) == record.day)
            let midnight = CalendarDay(epochSeconds: record.belongTime, timeZone: warsaw)
            #expect(midnight == record.day)
        }
    }
}

@Suite struct Scenarios {
    @Test func goodNight() async throws {
        let results = try await DemoResults(.goodNight)
        let recovery = try results.recovery()
        #expect(recovery.phase == .full)
        #expect(try #require(recovery.score) >= 80)
        #expect(recovery.signals == .usual)
        // Every contributor has data, so every tile and sentence can be seen.
        #expect(recovery.contributors.allSatisfy { $0.score != nil })
        #expect(results.nights.count > 110)
        #expect(results.loads.count > 110)
        #expect(results.loads[day(55)] == nil)
        #expect(try #require(results.loads[day(1)]).workouts > 50)
        #expect(results.loads[day(1)]?.missingWorkoutMinutes == 0)
        let database = results.database
        #expect(try await database.workouts(in: day(1)...day(0)).count == 1)
        #expect(try await !database.records(.spo2, on: day(0)).isEmpty)
        #expect(try await database.profile() == demo(.goodNight).profile)
        // Scores differ from day to day, some days have none, and the ill days stand out.
        let scores = try (0..<30).map { try results.recovery($0).score }
        #expect(scores.contains(nil))
        #expect(Set(scores.compactMap(\.self)).count > 5)
        #expect(try results.recovery(39).signals == .alert)
    }

    /// All five results of the Today screen can be seen, also those that do not come from the strap.
    @Test func scoresOfTheDay() async throws {
        let today = day(0)...day(0)
        let good = try await demo(.goodNight).makeDatabase()
        #expect(try await good.sleepScores(in: today)[day(0)]?.source == .strap)
        #expect(try await good.trainingReadiness(in: today)[day(0)]?.score != nil)
        let energy = try #require(try await good.energies(in: today)[day(0)])
        #expect(energy.latest != nil && energy.atWake != nil && energy.withheld == nil)
        #expect(try #require(energy.course).samples.count > 100)
        #expect(try await good.loadFocuses(in: today)[day(0)]?.withheld == nil)
        #expect(try await good.vo2Max(in: today)[day(0)]?.source == .strap)

        let missing = try await demo(.missingData).makeDatabase()
        #expect(try await missing.sleepScores(in: today)[day(0)]?.source == .own)
        #expect(try await missing.vo2Max(in: today)[day(0)]?.source == .estimate)
        #expect(
            try await missing.trainingReadiness(in: today)[day(0)]?.withheld
                == .noRecovery(.nightNotValid([.rmssd])))

        let first = try await demo(.firstDay).makeDatabase()
        #expect(try await first.sleepScores(in: today)[day(0)]?.withheld == .noNight)
        #expect(try await first.energies(in: today)[day(0)]?.withheld == .noSleepYet)
        #expect(try await first.loadFocuses(in: today)[day(0)]?.withheld == .tooFewDays(have: 0, need: 7))
        #expect(
            try await first.vo2Max(in: today)[day(0)]?.withheld == .tooFewNights(have: 0, need: 5))
    }

    @Test func weakNight() async throws {
        let recovery = try await DemoResults(.weakNight).recovery()
        #expect(try #require(recovery.score) < 50)
        #expect(recovery.phase == .full)
        #expect(recovery.signals != .usual)
    }

    @Test func firstDay() async throws {
        let results = try await DemoResults(.firstDay)
        #expect(results.nights.isEmpty)
        #expect(try results.recovery().withheld == .tooFewNights(have: 0, need: 7))
        #expect(try await !results.database.records(.activity, on: day(0)).isEmpty)
        #expect(try await results.database.records(.activity, on: day(1)).isEmpty)
    }

    @Test func fiveNights() async throws {
        let results = try await DemoResults(.fiveNights)
        #expect(results.nights.count == 5)
        #expect(results.nights.values.allSatisfy { $0.isValid })
        // Last night is judged, so only the four before it count.
        #expect(try results.recovery().withheld == .tooFewNights(have: 4, need: 7))
        #expect(try results.recovery().score == nil)
    }

    @Test func missingData() async throws {
        let recovery = try await DemoResults(.missingData).recovery()
        #expect(recovery.withheld == .nightNotValid([.rmssd]))
        #expect(recovery.contributor(.hrv)?.missing == .notMeasured)
        #expect(recovery.contributor(.skinTemperature)?.missing == .notMeasured)
        #expect(recovery.contributor(.bloodOxygen)?.missing == .notMeasured)
        #expect(recovery.contributor(.previousLoad)?.missing == .notMeasured)
        #expect(recovery.contributor(.sleep)?.score != nil)
    }

    @Test func staleSync() async throws {
        let results = try await DemoResults(.staleSync)
        #expect(try results.recovery().withheld == .noNight)
        #expect(try results.recovery(3).score != nil)
        let synced = try #require(try await results.database.lastCompleteSync())
        #expect(morning.timeIntervalSince(synced) > 2 * 86_400)
        #expect(
            try await results.database.latest(.activity).map { $0.time < Int(synced.timeIntervalSince1970) } == true)
        await #expect(throws: StrapError.notConnected) {
            for try await _ in demo(.staleSync).liveHeartRate() {}
        }
    }
}

@Suite struct Live {
    @Test func streamIsRepeatableAndDatedFromTheScenario() async throws {
        func collect() async throws -> [HeartRateSample] {
            var samples: [HeartRateSample] = []
            for try await sample in demo(.goodNight).liveHeartRate(.workout, every: .microseconds(1)) {
                samples.append(sample)
                if samples.count == 30 { break }
            }
            return samples
        }
        let samples = try await collect()
        #expect(try await collect() == samples)
        #expect(samples.first?.date == morning)
        #expect(samples.last?.date == morning.addingTimeInterval(29))
    }

    /// Stairs are hidden, and a training in two records is one.
    @Test func theStrapRecordsMoreThanTrainings() async throws {
        let data = demo(.goodNight)
        let database = try await data.makeDatabase()
        let today = DayNumber(CalendarDay(epochSeconds: Int(data.now.timeIntervalSince1970), timeZone: data.timeZone))
        let found = try await database.strapTrainings(in: CalendarDay(today - 89)...CalendarDay(today))
        #expect(found.trainings.contains { $0.records.count == 2 })
        #expect(found.hidden.count > 5)
        #expect(found.hidden.allSatisfy { $0.summary.totalSeconds == 300 })
    }

    @Test func workoutGoesThroughAllZonesAndLosesThePulseOnce() throws {
        let data = demo(.goodNight)
        let values = (0..<1500).map { data.liveBPM(.workout, at: $0) }
        #expect(values.count { $0 == nil } == 8)
        let maximum = try #require(MaximumHeartRate(age: 36))
        let zones = Set(values.compactMap(\.self).compactMap { HeartRateZone(heartRate: Double($0), maximum: maximum) })
        #expect(zones == Set(HeartRateZone.allCases))
        #expect(values.compactMap(\.self).allSatisfy { $0 <= maximum.value })
    }

    @Test func restStaysCalm() {
        let data = demo(.goodNight)
        #expect((0..<600).allSatisfy { (50...75).contains(data.liveBPM(.rest, at: $0) ?? 0) })
    }
}

@Test func morningIsAlways941() {
    let evening = Date(timeIntervalSince1970: 1_796_892_060 + 12 * 3600)
    #expect(DemoData.morning(of: evening, timeZone: warsaw) == morning)
}

@Suite struct DemoSyncTests {
    @Test func syncMovesOnlyItsTime() async throws {
        let demo = demo(.fiveNights)
        let database = try await demo.makeDatabase()
        let report = try await demo.sync(database, at: morning, pause: .zero) { _ in }
        #expect(report.isComplete)
        #expect(try await database.lastCompleteSync() == morning)
    }

    @Test func aStrapOutOfReachDoesNotSync() async throws {
        let demo = demo(.staleSync)
        let database = try await demo.makeDatabase()
        let before = try await database.lastCompleteSync()
        await #expect(throws: StrapError.notConnected) {
            _ = try await demo.sync(database, at: morning, pause: .zero) { _ in }
        }
        #expect(try await database.lastCompleteSync() == before)
    }
}
