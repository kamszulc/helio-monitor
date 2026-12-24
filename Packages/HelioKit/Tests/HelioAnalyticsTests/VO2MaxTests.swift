import Testing

@testable import HelioAnalytics

@Suite struct VO2MaxTests {
    private let person = VO2Max.Person(age: 36, sex: .male, heightCentimetres: 180, weightKilograms: 78)
    private let nights = usualNights(7)
    /// One training of two hours in a week.
    private let loads = (0..<7).map { makeLoad(scoredDay - $0, $0 == 3 ? [(120, 120)] : []) }

    private func result(
        _ readings: [VO2Max.Reading] = [], person: VO2Max.Person? = nil, nights: [Night]? = nil,
        loads: [DailyLoad]? = nil
    ) -> VO2Max {
        VO2Max(
            on: scoredDay, readings: readings, person: person ?? self.person, nights: nights ?? self.nights,
            loads: loads ?? self.loads)
    }

    /// 2.77 - 3.6 - 0.17 x 24.07 - 0.03 x 55 + 1.76 + 18.07 = 13.26 MET, 46.4 ml/kg/min, give or take 5.1.
    @Test func estimateByHand() throws {
        let result = result()
        let estimate = try #require(result.estimate)
        #expect(result.value == 46 && result.source == .estimate && result.measuredOn == scoredDay)
        #expect(result.range == 41...51)
        #expect(estimate.weeklyMinutes == 120 && estimate.activityScore == 1.76)
        #expect(estimate.restingHeartRate == 55 && abs(estimate.bodyMassIndex - 24.07) < 0.01)
        let woman = VO2Max.Person(age: 36, sex: .female, heightCentimetres: 180, weightKilograms: 78)
        // 2.77 MET less.
        #expect(self.result(person: woman).value == 37)
    }

    @Test(arguments: [(0.0, 0.0), (19.9, 0), (20, 1.06), (60, 1.76), (180, 1.76), (180.1, 3.03)])
    func activity(minutes: Double, score: Double) {
        #expect(VO2Max.activityScore(weeklyMinutes: minutes) == score)
    }

    @Test func theStrapComesFirst() {
        let old = VO2Max.Reading(day: scoredDay - 20, measured: 51.6, lastValid: 51)
        let new = VO2Max.Reading(day: scoredDay - 2, measured: nil, lastValid: 50)
        let measured = result([new, old])
        #expect(measured.value == 52 && measured.source == .strap && measured.measuredOn == scoredDay - 20)
        #expect(measured.range == nil && measured.estimate?.value == 46)
        #expect(result([new]).source == .strapLastValid && result([new]).value == 50)
        // Too old, still to come, or impossible.
        for reading in [(-90, 50.0), (1, 50), (-1, 19), (-1, 91)] {
            let reading = VO2Max.Reading(day: scoredDay + reading.0, measured: reading.1, lastValid: nil)
            #expect(result([reading]).source == .estimate)
        }
        for limit in [20.0, 90] {
            #expect(result([.init(day: scoredDay, measured: limit, lastValid: nil)]).value == Int(limit))
        }
    }

    @Test func withoutDataThereIsAReason() {
        let nobody = VO2Max.Person(age: nil, sex: nil, heightCentimetres: 180, weightKilograms: nil)
        #expect(result(person: nobody).withheld == .profileIncomplete([.age, .sex, .weight]))
        #expect(result(person: nobody).value == nil)
        let young = VO2Max.Person(age: 19, sex: .male, heightCentimetres: 180, weightKilograms: 78)
        #expect(result(person: young).withheld == .ageOutOfRange)
        #expect(result(nights: usualNights(4)).withheld == .tooFewNights(have: 4, need: 5))
        #expect(result(loads: Array(loads.prefix(6))).withheld == .tooFewDays(have: 6, need: 7))
    }
}
