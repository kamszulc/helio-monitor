import Foundation
import HelioLanguage
import HelioTestSupport
import Testing

@testable import HelioAnalytics

private typealias Kind = Recovery.Contributor.Kind

/// A worn day with a workout at a steady heart rate, so the load is proportional to `minutes`.
private func load(_ day: DayNumber, minutes: Int) -> DailyLoad {
    let start = day.rawValue * 86_400
    let heart = (0..<1000).map { Sample(time: start + $0 * 60, value: $0 < minutes ? 150 : 60) }
    let workout = WorkoutInput(start: start, end: start + minutes * 60)
    let reserve = HeartRateReserve(resting: 60, maximum: MaximumHeartRate(tested: 190)!, sex: nil)!
    return DailyLoad(
        DayInput(day: day, time: start..<start + 86_400, heartRate: heart, workouts: [workout]), reserve: reserve)!
}

private func recovery(
    _ night: Night? = makeNight(), after usual: [Night] = usualNights(14), loads: [DailyLoad] = []
) -> Recovery {
    RecoveryHistory(nights: usual + [night].compactMap(\.self), loads: loads, sleepNeed: 450).recovery(on: scoredDay)
}

private func score(_ kind: Kind, _ recovery: Recovery) -> Int? { recovery.contributor(kind)?.score }

/// Works the result out again from public values only.
private func expectReproducible(_ recovery: Recovery, _ location: SourceLocation = #_sourceLocation) {
    let scored = recovery.contributors.filter { $0.score != nil }
    let weights = scored.reduce(0) { $0 + $1.kind.weight }
    let average = Double(scored.reduce(0) { $0 + $1.kind.weight * $1.score! }) / Double(weights)
    let impacts = scored.reduce(0) { $0 + $1.impact! }
    #expect(abs(Double(Recovery.usualScore) + impacts - average) < 1e-9, sourceLocation: location)
    let rounded = Int(average.rounded())
    #expect(recovery.score == min(rounded, recovery.limit?.score ?? rounded), sourceLocation: location)
}

@Suite(.language(.polish)) struct RecoveryTests {
    @Test func weightsAddUpWithRoomForTheUnscoredOne() {
        // §5 gives 97 %: the weights are scaled over what is present anyway.
        #expect(Kind.allCases.reduce(0) { $0 + $1.weight } == 97)
    }

    @Test func usualNight() {
        let loads = (1...10).map { load(scoredDay - $0, minutes: 30) }
        let result = recovery(loads: loads)
        #expect(result.phase == .full)
        #expect(result.contributors.map(\.kind) == Kind.allCases)
        #expect(result.contributors.map(\.score) == [80, 80, 80, 100, 80, 80, 100, 100, 100])
        // (80 * 78 + 100 * 19) / 97
        #expect(result.score == 84)
        #expect(result.limit == nil)
        #expect(result.withheld == nil)
        #expect(result.contributor(.lowestHeartRateTiming)?.impact == 0)
        #expect(result.sentence == "Żaden składnik nie przeważył.")
        expectReproducible(result)
    }

    @Test(arguments: [
        (0, Recovery.Phase.collecting), (6, .collecting), (7, .learning), (13, .learning), (14, .full), (60, .full),
    ])
    func phases(nights: Int, phase: Recovery.Phase) {
        let result = recovery(after: usualNights(nights))
        #expect(result.phase == phase)
        #expect(result.baselineNights == nights)
        #expect((result.score == nil) == (phase == .collecting))
        #expect(result.withheld == (phase == .collecting ? .tooFewNights(have: nights, need: 7) : nil))
        if phase == .collecting {
            #expect(result.contributor(.hrv)?.missing == .tooLittleHistory(have: nights, need: 7))
            #expect(result.contributor(.hrv)?.value.map { $0.rounded() } == 50)
            #expect(result.contributors.allSatisfy { $0.impact == nil })
            #expect(result.sentence.contains("\(nights) z 7"))
        }
    }

    @Test func nightsThatAreNotValidDoNotCount() {
        let nights = usualNights(6) + [makeNight(scoredDay - 7, hrv: nil)]
        #expect(recovery(after: nights).phase == .collecting)
    }

    @Test func noScoreWithoutHRVAndHeartRate() {
        let result = recovery(makeNight(hrv: nil, heartRate: nil))
        #expect(result.score == nil)
        #expect(result.withheld == .nightNotValid([.rmssd, .heartRate]))
        #expect(result.contributor(.hrv)?.missing == .notMeasured)
        #expect(result.contributor(.restingHeartRate)?.missing == .notMeasured)
        #expect(score(.sleep, result) == 80)
        #expect(result.sentence == "Brak wyniku, bo z tej nocy jest za mało danych: HRV, tętno.")

        let noHRV = recovery(makeNight(hrv: nil))
        #expect(noHRV.contributor(.restingHeartRate)?.missing == .nightNotValid)
        #expect(noHRV.contributor(.restingHeartRate)?.value == 55)
        #expect(noHRV.score == nil)
    }

    @Test func noNight() {
        let result = recovery(nil)
        #expect(result.score == nil)
        #expect(result.withheld == .noNight)
        #expect(result.contributor(.sleep)?.value == nil)
        #expect(result.sentence == "Brak wyniku, bo nie ma zapisanego snu z tej nocy.")
    }

    @Test func missingContributorsAreLeftOut() {
        let result = recovery(makeNight(skin: nil, breathing: nil, oxygen: nil))
        for kind in [Kind.skinTemperature, .breathingRate, .bloodOxygen, .previousLoad] {
            #expect(result.contributor(kind)?.score == nil)
            #expect(result.contributor(kind)?.impact == nil)
            #expect(result.contributor(kind)?.missing == .notMeasured)
        }
        // (80 * 68 + 100 * 12) / 80
        #expect(result.score == 83)
        expectReproducible(result)
    }

    @Test func restingHeartRateAloneIsMissingWithoutALongEnoughWindow() {
        // 160 minutes, never 20 of any 30 in a row.
        let start = scoredDay.rawValue * 86_400 - 3600
        let sleep = SleepSession(start: start, end: start + 480 * 60, awakeMinutes: 30)
        let night = Night(
            NightInput(
                day: scoredDay, sleep: sleep,
                heartRate: (0..<160).map { Sample(time: start + $0 * 180, value: 55) },
                rmssd: (0..<20).map { Sample(time: start + $0 * 300, value: 50) }))
        let result = recovery(night)
        #expect(night.isValid)
        #expect(result.contributor(.restingHeartRate)?.missing == .notMeasured)
        #expect(result.score != nil)
        expectReproducible(result)
    }

    @Test(arguments: [(0.4, 80.0), (-0.5, 80), (1.5, 92.93), (-1.5, 54.89), (-2.5, 27.02)])
    func zToScore(z: Double, expected: Double) {
        #expect(abs(Morning.score(z) - expected) < 0.01)
    }

    @Test func hrvCombinesTonightWithTheWeek() {
        // Spread 0.05: tonight z = -2, the 7-day average -2/7. 0.4 * -2 + 0.6 * -2/7 = -0.971, less the dead zone.
        let result = recovery(makeNight(hrv: 50 * exp(-0.1)))
        #expect(score(.hrv, result) == 70)
        #expect(result.weekNights == 7)
        // Two nights this week are too few for an average: tonight alone, z = -2.
        let alone = recovery(
            makeNight(hrv: 50 * exp(-0.1)), after: [makeNight(scoredDay - 1)] + usualNights(14, before: scoredDay - 7))
        #expect(alone.weekNights == nil)
        #expect(score(.hrv, alone) == 40)
    }

    @Test func lowerRestingHeartRateIsBetter() {
        // Floor of 2 bpm: 4 bpm is z = 2.
        #expect(score(.restingHeartRate, recovery(makeNight(restingHeartRate: 51))) == 96)
        #expect(score(.restingHeartRate, recovery(makeNight(heartRate: 59))) == 40)
    }

    @Test func temperatureAndBreathingCountBothWays() {
        for skin in [33.7, 34.3] { #expect(score(.skinTemperature, recovery(makeNight(skin: skin))) == 40) }
        for rate in [14.0, 16] { #expect(score(.breathingRate, recovery(makeNight(breathing: rate))) == 40) }
    }

    @Test func onlyADropOfOxygenCounts() {
        for (oxygen, expected) in [(99.0, 100), (96, 100), (95, 75), (94, 50), (90, 0)] {
            #expect(score(.bloodOxygen, recovery(makeNight(oxygen: oxygen))) == expected)
        }
    }

    @Test(arguments: [(450, 100), (330, 80), (270, 60), (210, 40)])
    func sleepBalance(asleep: Int, expected: Int) {
        #expect(score(.sleepBalance, recovery(makeNight(asleep: asleep))) == expected)
    }

    @Test func previousLoad() {
        func loads(yesterday: Int, earlier: Int = 7) -> [DailyLoad] {
            [load(scoredDay - 1, minutes: yesterday)] + (0..<earlier).map { load(scoredDay - 2 - $0, minutes: 40) }
        }
        #expect(score(.previousLoad, recovery(loads: loads(yesterday: 60))) == 100)
        #expect(score(.previousLoad, recovery(loads: loads(yesterday: 100))) == 75)
        #expect(score(.previousLoad, recovery(loads: loads(yesterday: 400))) == 30)
        #expect(score(.previousLoad, recovery(loads: loads(yesterday: 0))) == 100)
        let early = recovery(loads: loads(yesterday: 40, earlier: 6))
        #expect(early.contributor(.previousLoad)?.missing == .tooLittleHistory(have: 6, need: 7))
        let gap = recovery(loads: Array(loads(yesterday: 40).dropFirst()))
        #expect(gap.contributor(.previousLoad)?.missing == .notMeasured)
    }

    @Test func timingOfTheLowestHeartRateIsOnlyShown() throws {
        let timing = try #require(recovery().contributor(.lowestHeartRateTiming))
        #expect(timing.score == 100)
        #expect(timing.kind.weight == 0)
    }

    @Test func veryLowSignalLimitsTheResult() {
        // 0.45 °C is z = 3: 100 / (1 + e^-(1.19 * -2.5 + ln 4)) = 17.
        let warm = recovery(makeNight(skin: 34.45))
        #expect(score(.skinTemperature, warm) == 17)
        #expect(warm.score == 47)
        #expect(warm.limit == .init(score: 47, reason: .lowSignal(.skinTemperature)))
        #expect(warm.sentence == "Wynik ogranicza wyższa temperatura skóry, wyraźnie poza Twoją normą.")
        expectReproducible(warm)

        for (night, kind) in [
            (makeNight(hrv: 30), Kind.hrv), (makeNight(heartRate: 62), .restingHeartRate),
            (makeNight(breathing: 13), .breathingRate),
        ] {
            let result = recovery(night)
            #expect(result.limit?.reason == .lowSignal(kind))
            #expect(result.score == (score(kind, result) ?? 0) + 30)
            expectReproducible(result)
        }
    }

    @Test func scoreOfFortyAndLowOxygenDoNotLimit() {
        #expect(recovery(makeNight(skin: 34.3)).limit == nil)
        #expect(recovery(makeNight(oxygen: 90)).limit == nil)
    }

    @Test func alertLimitsTheResult() {
        // Two flagged nights in a row, then a quiet one still in the alert.
        let nights =
            usualNights(20, before: scoredDay - 2) + [
                makeNight(scoredDay - 2, heartRate: 59), makeNight(scoredDay - 1, heartRate: 59),
            ]
        let result = recovery(after: nights)
        #expect(result.signals == .alert)
        #expect(result.score == 54)
        #expect(result.limit == .init(score: 54, reason: .alert))
        #expect(result.sentence.contains("w ostatnich nocach"))
        expectReproducible(result)
        // The flagged nights are not part of what is usual.
        #expect(result.baselineNights == 20)
    }

    @Test func pastMorningDoesNotDependOnLaterNights() {
        let nights = usualNights(30) + [makeNight(hrv: 42)]
        let later = (1...20).map { makeNight(scoredDay + $0, hrv: 90, heartRate: 70) }
        let then = RecoveryHistory(nights: nights, sleepNeed: 480).recovery(on: scoredDay)
        let now = RecoveryHistory(nights: (nights + later).reversed(), sleepNeed: 480).recovery(on: scoredDay)
        #expect(then == now)
    }
}

@Suite(.language(.polish)) struct RecoverySentenceTests {
    @Test func examples() {
        #expect(recovery(makeNight(hrv: 65)).sentence == "Wynik podnosi głównie wyższe HRV.")
        #expect(
            recovery(makeNight(heartRate: 59, sleepScore: 45)).sentence
                == "Wynik obniżają głównie wyższe tętno spoczynkowe i słabszy sen.")
        #expect(
            recovery(makeNight(hrv: 65, sleepScore: 30)).sentence
                == "Wynik obniża głównie słabszy sen, a podnosi wyższe HRV.")
    }

    @Test func hrvOfTheWeekAgainstTonight() {
        let nights = (1...6).map { makeNight(scoredDay - $0, hrv: 40) } + usualNights(20, before: scoredDay - 6)
        let result = recovery(makeNight(hrv: 51), after: nights)
        #expect((result.contributor(.hrv)?.impact ?? 0) < 0)
        #expect(result.sentence.contains("niższe HRV z ostatnich dni"))
    }

    /// Every combination: a phrase that belongs to one side only appears when its contributor is on that side.
    @Test func alwaysAgreesWithTheImpact() {
        let sides: [(Kind, raising: String, lowering: String)] = [
            (.hrv, "wyższe HRV", "niższe HRV"),
            (.restingHeartRate, "niższe tętno spoczynkowe", "wyższe tętno spoczynkowe"),
            (.sleep, "dobry sen", "słabszy sen"),
        ]
        for hrv in [35.0, 46, 50, 54, 70] {
            for heartRate in [48.0, 52, 55, 57, 59, 65] {
                for sleep in [20, 60, 80, 99] {
                    let result = recovery(makeNight(hrv: hrv, heartRate: heartRate, sleepScore: sleep))
                    let sentence = result.sentence
                    expectReproducible(result)
                    for side in sides {
                        let impact = result.contributor(side.0)?.impact ?? 0
                        if sentence.contains(side.raising) { #expect(impact > 0) }
                        if sentence.contains(side.lowering) { #expect(impact < 0) }
                    }
                    guard result.limit == nil else { continue }
                    let impacts = result.contributors.compactMap(\.impact).filter { abs($0) >= 3 }
                    let named = impacts.sorted { abs($0) > abs($1) }.prefix(2)
                    #expect(sentence.contains("podnos") == named.contains { $0 > 0 })
                    #expect(sentence.contains("obniża") == named.contains { $0 < 0 })
                }
            }
        }
    }
}

@Suite(.language(.english)) struct EnglishRecoverySentenceTests {
    @Test func whatShapedTheScore() {
        #expect(recovery(makeNight()).sentence == "No single contributor stood out.")
        #expect(recovery(makeNight(hrv: 65)).sentence == "Your score went up mainly thanks to higher HRV.")
        #expect(
            recovery(makeNight(hrv: 65, sleepScore: 30)).sentence
                == "Your score went down mainly because of poorer sleep, and up thanks to higher HRV.")
    }

    @Test func noNight() {
        #expect(recovery(nil).sentence == "No score, because no sleep was recorded for this night.")
    }
}
