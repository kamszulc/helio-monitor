import Foundation
import HelioLanguage
import HelioTestSupport
import Testing

@testable import HelioAnalytics

@Suite(.language(.polish)) struct TrainingReadinessTests {
    private let midnight = scoredDay.rawValue * 86_400

    /// A month of the same easy day: 40 minutes at 60% of the reserve, 48.6 TRIMP, not a hard training.
    private var month: [DailyLoad] { (1...30).map { makeLoad(scoredDay - $0, [(120, 40)]) } }

    private func recovery(_ night: Night? = makeNight(), nights: Int = 30, loads: [DailyLoad]) -> Recovery {
        RecoveryHistory(
            nights: usualNights(nights) + [night].compactMap(\.self), loads: loads, sleepNeed: 450
        ).recovery(on: scoredDay)
    }

    private func readiness(
        _ night: Night? = makeNight(), nights: Int = 30, loads: [DailyLoad], hour: Double = 7
    ) -> TrainingReadiness {
        TrainingReadiness(
            recovery(night, nights: nights, loads: loads), loads: loads, at: midnight + Int(hour * 3600))
    }

    /// A usual night: 80, and 100 for the sleep balance (12) and the oxygen (3), so 80 + 20 x 15 / 93 = 83.
    /// Yesterday's load (4 at 100 points) would make it 84; here it must not count.
    @Test func aUsualMorning() throws {
        #expect(recovery(loads: month).score == 84)
        let result = readiness(loads: month)
        #expect(result.recovery == 83)
        #expect(result.score == 83)
        #expect(try #require(result.load).points == 0)
        #expect(result.lastHardTraining == nil)
        #expect(result.isYesterdayMeasured)
        #expect(result.advice == .hard && result.reason == nil)
        #expect(result.sentence == "Możesz dziś zrobić ciężki trening.")
    }

    /// 100 minutes at 60% of the reserve are 121.5 TRIMP, so they need 48 hours. They ended at 19:40, 12 hours before:
    /// 30 x 36 / 48 = 22.5 points. Fatigue is 48.6 + 0.1331 x 72.9 = 58.3, fitness 48.6 + 0.0235 x 72.9 = 50.3:
    /// (1.159 - 1.1) x 50 = 2.9 points.
    @Test func theMorningAfterAHardTraining() throws {
        let loads = [makeLoad(scoredDay - 1, [(120, 100)])] + month.dropFirst()
        let result = readiness(loads: loads, hour: 7 + 40.0 / 60)
        let training = try #require(result.lastHardTraining)
        #expect(training.hoursSince == 12 && training.hoursNeeded == 48)
        #expect(training.points == 23)
        let load = try #require(result.load)
        #expect(abs(load.fatigue - 58.31) < 0.02 && abs(load.fitness - 50.32) < 0.02)
        #expect(load.points == 3)
        #expect(result.score == 83 - 23 - 3)
        #expect(result.advice == .moderate && result.reason == .lastHardTraining)
        #expect(
            result.sentence == "Dziś lepszy będzie umiarkowany trening, bo od ciężkiego treningu minęło mało czasu.")
    }

    @Test(.language(.english)) func theAdviceInEnglish() {
        #expect(readiness(loads: month).sentence == "You can train hard today.")
        let loads = [makeLoad(scoredDay - 1, [(120, 100)])] + month.dropFirst()
        #expect(
            readiness(loads: loads, hour: 7 + 40.0 / 60).sentence
                == "A moderate workout is the better choice today because it has not been long since your hard workout."
        )
    }

    @Test func trainingTodayCountsAndAnEasyMorningDoesNotRest() throws {
        let morning = readiness(loads: month + [makeLoad(scoredDay)])
        #expect(try #require(morning.score) == 83)
        let trained = month + [makeLoad(scoredDay, start: 600, [(130, 60)])]
        #expect(try #require(readiness(loads: trained, hour: 12).score) < 60)
        // Not over yet at that time.
        #expect(readiness(loads: trained, hour: 10.5).lastHardTraining == nil)
    }

    @Test func pointsHaveLimits() {
        #expect(TrainingReadiness.Load(fatigue: 110, fitness: 100).points == 0)
        #expect(TrainingReadiness.Load(fatigue: 130, fitness: 100).points == 10)
        #expect(TrainingReadiness.Load(fatigue: 500, fitness: 100).points == 30)
        #expect(TrainingReadiness.Load(fatigue: 0, fitness: 0).points == 0)
        var load = LoadParts()
        load.add(60, to: .lowAerobic)
        let training = MeasuredTraining(start: 0, end: 3600, load: load)
        #expect(TrainingReadiness.HardTraining(training, at: 3600)?.points == 30)
        #expect(TrainingReadiness.HardTraining(training, at: 3600 * 25)?.points == 0)
        #expect(TrainingReadiness.HardTraining(training, at: 3599) == nil)
    }

    @Test func theScoreStaysWithinItsScale() throws {
        let hard = (1...30).map { makeLoad(scoredDay - $0, $0 < 5 ? [(150, 120)] : [(120, 20)]) }
        let worst = readiness(makeNight(hrv: 15, heartRate: 80, asleep: 200, sleepScore: 5), loads: hard, hour: 0)
        #expect(worst.score == 0)
        #expect(worst.advice == .rest)
        let best = readiness(makeNight(hrv: 150, heartRate: 35, sleepScore: 100), loads: month)
        #expect((91...100).contains(try #require(best.score)))
    }

    @Test func withoutDataThereIsAReason() {
        #expect(readiness(nil, loads: month).withheld == .noRecovery(.noNight))
        #expect(
            readiness(nights: 4, loads: month).withheld == .noRecovery(.tooFewNights(have: 4, need: 7)))
        let few = readiness(loads: Array(month.prefix(4)))
        #expect(few.withheld == .tooFewDays(have: 4, need: 7))
        #expect(few.score == nil && few.advice == nil && few.recovery != nil)
        #expect(few.sentence.contains("4 z 7"))
        let unknown = TrainingReadiness(recovery(loads: []), loads: [], at: midnight, hasMaximumHeartRate: false)
        #expect(unknown.withheld == .noMaximumHeartRate)
        // The strap was off yesterday: a score, with a warning.
        let gap = readiness(loads: Array(month.dropFirst()))
        #expect(gap.score == 83 && !gap.isYesterdayMeasured)
    }
}
