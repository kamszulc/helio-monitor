import Testing

@testable import HelioAnalytics

@Suite struct LoadFocusTests {
    private func loads(_ trainings: [[(heartRate: Double, minutes: Int)]], worn: Int = 10) -> [DailyLoad] {
        (0..<worn).map { makeLoad(scoredDay - $0, $0 < trainings.count ? trainings[$0] : []) }
    }

    /// Per minute 0.8357 at 50% of the reserve, 1.7178 at 70% and 3.2425 at 90%.
    @Test func sharesByHand() throws {
        let training: [(heartRate: Double, minutes: Int)] = [(110, 40), (130, 10), (150, 5)]
        let focus = LoadFocus(on: scoredDay, loads: loads([training, training, training]))
        #expect(abs(focus.load.lowAerobic - 3 * 33.43) < 0.05)
        #expect(abs(focus.load.highAerobic - 3 * 17.18) < 0.05)
        #expect(abs(focus.load.anaerobic - 3 * 16.21) < 0.05)
        #expect(abs(try #require(focus.share(of: .lowAerobic)) - 0.500) < 0.001)
        #expect(abs(try #require(focus.share(of: .highAerobic)) - 0.257) < 0.001)
        #expect(abs(try #require(focus.share(of: .anaerobic)) - 0.243) < 0.001)
        #expect(focus.missing.isEmpty)
        #expect(focus.trainingDays == 3 && focus.wornDays == 10)
        let day = try #require(loads([training]).first)
        #expect(abs(day.workouts - day.trainings[0].load.total) < 1e-9)
        #expect(day.trainings[0].effortMinutes == 55)
    }

    @Test(arguments: [
        (0.0, "lowAerobic"), (0.599, "lowAerobic"), (0.6, "highAerobic"), (0.849, "highAerobic"), (0.85, "anaerobic"),
        (1.2, "anaerobic"),
    ])
    func limitsBelongToTheHarderKind(share: Double, kind: String) {
        #expect(LoadParts.Kind(share: share).rawValue == kind)
    }

    @Test func whatLacksMostComesFirst() throws {
        let easy = LoadFocus(on: scoredDay, loads: loads(Array(repeating: [(100, 60)], count: 3)))
        #expect(easy.share(of: .lowAerobic) == 1)
        #expect(easy.share(of: .anaerobic) == 0)
        #expect(easy.missing == [.highAerobic, .anaerobic])
        let hard = LoadFocus(on: scoredDay, loads: loads(Array(repeating: [(150, 20)], count: 3)))
        #expect(hard.missing == [.lowAerobic, .highAerobic])
    }

    @Test func tooLittleHistory() {
        let training: [(heartRate: Double, minutes: Int)] = [(120, 30)]
        #expect(LoadFocus(on: scoredDay, loads: []).withheld == .tooFewDays(have: 0, need: 7))
        #expect(
            LoadFocus(on: scoredDay, loads: [], hasMaximumHeartRate: false).withheld == .noMaximumHeartRate)
        let week = LoadFocus(on: scoredDay, loads: loads([training, training, training], worn: 6))
        #expect(week.withheld == .tooFewDays(have: 6, need: 7))
        #expect(week.share(of: .lowAerobic) == nil && week.missing.isEmpty)
        #expect(
            LoadFocus(on: scoredDay, loads: loads([training, training])).withheld
                == .tooFewTrainingDays(have: 2, need: 3))
        // Four weeks, today included.
        let old = (27...40).map { makeLoad(scoredDay - $0, training) }
        #expect(LoadFocus(on: scoredDay, loads: old).trainingDays == 1)
    }

    @Test func trainingsAcrossABreakAndMidnightAreOne() {
        let parts = [
            MeasuredTraining(start: 0, end: 3600, effortMinutes: 50),
            MeasuredTraining(start: 3600 + 1200, end: 7200, effortMinutes: 10),
            MeasuredTraining(start: 7200 + 1201, end: 9000, effortMinutes: 5),
        ]
        let merged = MeasuredTraining.merged(parts.reversed())
        #expect(merged.map(\.end) == [7200, 9000])
        #expect(merged.map(\.effortMinutes) == [60, 5])
    }
}
