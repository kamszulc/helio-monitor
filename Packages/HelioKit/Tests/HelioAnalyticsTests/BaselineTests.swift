import Foundation
import Testing

@testable import HelioAnalytics

private let today = DayNumber(year: 2027, month: 4, day: 10)

/// Valid when it has 6 RMSSD samples. Heart rate 55, RMSSD 50, skin temperature as given.
private func night(_ day: DayNumber, rmssdSamples: Int = 6, skin: Double? = 34) -> Night {
    func samples(_ value: Double, _ count: Int) -> [Sample] {
        (0..<count).map { Sample(time: $0 * 60, value: value) }
    }
    return Night(
        NightInput(
            day: day, sleep: SleepSession(start: 0, end: 480 * 60, awakeMinutes: 0), heartRate: samples(55, 480),
            rmssd: samples(50, rmssdSamples), skinTemperature: skin.map { samples($0, 30) } ?? [],
            breathingRate: samples(15, 1), bloodOxygen: samples(97, 5)))
}

@Suite struct BaselineTests {
    @Test func medianAndMADByHand() throws {
        // Sorted 50 52 53 55 56 58 60: median 55. Distances 5 3 2 0 1 3 5: median 3.
        let odd = try #require(Baseline([60, 50, 55, 53, 58, 52, 56], minimumSpread: 2))
        #expect(odd.center == 55)
        #expect(abs(odd.spread - 4.4478) < 1e-9)
        #expect(odd.count == 7)
        #expect(abs(odd.zScore(59.4478) - 1) < 1e-9)
        #expect(abs(odd.zScore(46.1044) + 2) < 1e-9)
        // With 62: median 55.5. Distances 5.5 3.5 2.5 0.5 0.5 2.5 4.5 6.5: median 3.
        let even = try #require(Baseline([60, 50, 55, 53, 58, 52, 56, 62], minimumSpread: 2))
        #expect(even.center == 55.5)
        #expect(abs(even.spread - 4.4478) < 1e-9)
    }

    @Test func needsSevenValues() {
        #expect(Baseline([], minimumSpread: 2) == nil)
        #expect(Baseline(Array(repeating: 55, count: 6), minimumSpread: 2) == nil)
        #expect(Baseline(Array(repeating: 55, count: 7), minimumSpread: 2) != nil)
    }

    @Test func oneOutlierBarelyMatters() throws {
        // A mean would move to 61 and the standard deviation to 16.
        let baseline = try #require(Baseline([54, 55, 56, 55, 54, 56, 97], minimumSpread: 0.1))
        #expect(baseline.center == 55)
        #expect(abs(baseline.spread - 1.4826) < 1e-9)
    }

    @Test(arguments: [
        (NightSignal.hrv, 0.05), (.restingHeartRate, 2), (.sleepHeartRate, 2), (.breathingRate, 0.5),
        (.skinTemperature, 0.15), (.bloodOxygen, 0.5),
    ])
    func steadyHistoryHasTheMinimumSpread(signal: NightSignal, spread: Double) throws {
        let nights = (1...7).map { night(today - $0) }
        let baseline = try #require(Baseline(of: signal, before: today, in: nights))
        #expect(baseline.spread == spread)
        #expect(baseline.center == signal.value(of: nights[0]))
    }

    @Test func onlyValidNightsShapeHRVAndHeartRate() {
        let nights = (1...6).map { night(today - $0) } + [night(today - 7, rmssdSamples: 5)]
        for signal in [NightSignal.hrv, .restingHeartRate, .sleepHeartRate] {
            #expect(signal.history(before: today, in: nights).count == 6)
            #expect(Baseline(of: signal, before: today, in: nights) == nil)
        }
        for signal in [NightSignal.breathingRate, .skinTemperature, .bloodOxygen] {
            #expect(Baseline(of: signal, before: today, in: nights)?.count == 7)
        }
    }

    @Test func nightsWithoutTheValueAreSkipped() {
        let nights = (1...7).map { night(today - $0) } + [night(today - 8, skin: nil)]
        #expect(Baseline(of: .skinTemperature, before: today, in: nights)?.count == 7)
        #expect(Baseline(of: .hrv, before: today, in: nights)?.count == 8)
    }

    /// The 60 nights reach back over the clock change of 28 March 2027.
    @Test func looksBackSixtyNightsWithoutTonight() {
        let nights = (-1...70).map { night(today - $0, skin: $0 == 60 ? 30 : $0 > 60 || $0 < 1 ? 40 : 34) }
        let history = NightSignal.skinTemperature.history(before: today, in: nights.shuffled())
        #expect(history.count == 60)
        #expect(history.contains(30))
        #expect(!history.contains(40))
    }
}

@Suite struct DayNumberTests {
    @Test func agreesWithTheCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // 1970 to 2105, with the leap years 2000 and not 2100.
        for number in stride(from: 0, to: 49_500, by: 1) {
            let date = Date(timeIntervalSince1970: Double(number) * 86_400)
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            let day = DayNumber(
                year: try #require(parts.year), month: try #require(parts.month), day: try #require(parts.day))
            guard day.rawValue == number else {
                Issue.record("\(parts) gives \(day.rawValue), not \(number)")
                return
            }
        }
    }

    @Test func daysFollowEachOtherAcrossClockChanges() {
        #expect(DayNumber(year: 2027, month: 3, day: 27) + 2 == DayNumber(year: 2027, month: 3, day: 29))
        #expect(DayNumber(year: 2026, month: 10, day: 26) - 2 == DayNumber(year: 2026, month: 10, day: 24))
        #expect(DayNumber(year: 2026, month: 12, day: 31) < DayNumber(year: 2027, month: 1, day: 1))
    }
}
