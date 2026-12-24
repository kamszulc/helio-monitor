import Testing

@testable import HelioAnalytics

private let today = DayNumber(year: 2027, month: 4, day: 10)

/// One value per minute from minute 0.
private func minutes(_ values: [Double]) -> [Sample] {
    values.enumerated().map { Sample(time: $0 * 60, value: $1) }
}

private func night(_ day: DayNumber, resting: Double, isValid: Bool = true) -> Night {
    Night(
        NightInput(
            day: day, sleep: SleepSession(start: 0, end: 480 * 60, awakeMinutes: 0),
            heartRate: minutes(Array(repeating: resting, count: 480)),
            rmssd: minutes(Array(repeating: 50, count: isValid ? 6 : 5))))
}

@Suite struct MaximumHeartRateTests {
    @Test func testedValueAlwaysWins() throws {
        let maximum = try #require(MaximumHeartRate(tested: 185, age: 40, strapValue: 190, observedPeak: 200))
        #expect(maximum.value == 185)
        #expect(maximum.source == .tested)
        #expect(!maximum.isRaised)
    }

    @Test(arguments: [(20, 194), (35, 184), (40, 180), (60, 166)])
    func tanaka(age: Int, expected: Int) throws {
        let maximum = try #require(MaximumHeartRate(age: age, strapValue: 200))
        #expect(maximum.value == expected)
        #expect(maximum.source == .age)
    }

    @Test func outOfRangeValuesAreIgnored() {
        #expect(MaximumHeartRate(tested: 119, age: 40)?.source == .age)
        #expect(MaximumHeartRate(tested: 120, age: 40)?.value == 120)
        #expect(MaximumHeartRate(tested: 230, age: 40)?.value == 230)
        #expect(MaximumHeartRate(tested: 231, age: 40)?.source == .age)
        #expect(MaximumHeartRate(age: 0, strapValue: 187)?.source == .strap)
        #expect(MaximumHeartRate(strapValue: 139) == nil)
        #expect(MaximumHeartRate(strapValue: 226) == nil)
        #expect(MaximumHeartRate(observedPeak: 180) == nil)
    }

    @Test(arguments: [(170.0, 180, false), (180, 180, false), (188, 188, true), (195, 195, true), (205, 195, true)])
    func peaksRaiseAnEstimateByAtMostFifteen(peak: Double, expected: Int, isRaised: Bool) {
        let maximum = MaximumHeartRate(age: 40, observedPeak: peak)
        #expect(maximum?.value == expected)
        #expect(maximum?.isRaised == isRaised)
    }

    @Test func dayPeakNeedsANeighbour() {
        #expect(MaximumHeartRate.dayPeak(heartRate: minutes([120, 150, 160, 190, 130])) == 160)
        #expect(MaximumHeartRate.dayPeak(heartRate: minutes([120, 131])) == nil)
        #expect(
            MaximumHeartRate.dayPeak(heartRate: [Sample(time: 0, value: 150), Sample(time: 120, value: 150)]) == nil)
        #expect(MaximumHeartRate.dayPeak(heartRate: minutes([221, 221, 100, 100])) == 100)
        #expect(MaximumHeartRate.dayPeak(heartRate: []) == nil)
    }

    @Test func strapMaximumNeedsBacking() {
        let day = minutes([150, 160])
        #expect(MaximumHeartRate.dayPeak(heartRate: day, strapMaximum: 170) == 170)
        #expect(MaximumHeartRate.dayPeak(heartRate: day, strapMaximum: 171) == 160)
        #expect(MaximumHeartRate.dayPeak(heartRate: day, strapMaximum: 155) == 160)
        #expect(MaximumHeartRate.dayPeak(heartRate: [], strapMaximum: 170) == nil)
    }

    @Test func observedPeakNeedsTwoDays() {
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: [today: 200]) == nil)
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: [today: 200, today - 1: 196]) == nil)
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: [today: 200, today - 1: 197]) == 197)
        let peaks = [today: 200.0, today - 1: 188, today - 2: 186, today - 3: 186]
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: peaks) == 186)
    }

    @Test func observedPeakLooksBackNinetyDays() {
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: [today: 190, today - 89: 190]) == 190)
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: [today: 190, today - 90: 190]) == nil)
        #expect(MaximumHeartRate.observedPeak(on: today, dayPeaks: [today: 190, today + 1: 190]) == nil)
    }
}

@Suite struct DaytimeRestingHeartRateTests {
    @Test func prefersTheStrapsDailyValues() {
        let daily = [today: 58.0, today - 5: 60, today - 13: 65, today - 14: 90, today + 1: 90]
        #expect(DaytimeRestingHeartRate.value(on: today, daily: daily, nights: [night(today, resting: 50)]) == 60)
    }

    @Test func nightsGetTheTypicalGap() {
        let nights = [night(today, resting: 50), night(today - 1, resting: 52), night(today - 2, resting: 54)]
        #expect(DaytimeRestingHeartRate.value(on: today, daily: [:], nights: nights) == 55)
    }

    @Test func nightsGetTheUsersOwnGap() {
        let nights = [night(today, resting: 50), night(today - 20, resting: 51), night(today - 21, resting: 52)]
        let daily = [today - 20: 57.0, today - 21: 60]
        #expect(DaytimeRestingHeartRate.value(on: today, daily: daily, nights: nights) == 57)
    }

    @Test func nothingRecentIsNoData() {
        #expect(DaytimeRestingHeartRate.value(on: today, daily: [:], nights: []) == nil)
        #expect(DaytimeRestingHeartRate.value(on: today, daily: [today: 0], nights: []) == nil)
        let unusable = [night(today, resting: 50, isValid: false), night(today - 14, resting: 50)]
        #expect(DaytimeRestingHeartRate.value(on: today, daily: [today - 14: 60], nights: unusable) == nil)
    }
}

@Suite struct HeartRateReserveTests {
    @Test func shareIsLimited() throws {
        let maximum = try #require(MaximumHeartRate(tested: 160))
        let reserve = try #require(HeartRateReserve(resting: 60, maximum: maximum, sex: nil))
        #expect(reserve.share(at: 50) == 0)
        #expect(reserve.share(at: 110) == 0.5)
        #expect(reserve.share(at: 160) == 1)
        #expect(reserve.share(at: 200) == 1.2)
        #expect(reserve.trimpPerMinute(at: 60) == 0)
        #expect(HeartRateReserve(resting: 160, maximum: maximum, sex: nil) == nil)
    }

    /// The document: an hour at 60 % on the men's curve is about 73, and 80 % weighs about 3 times 50 %.
    @Test func trimpByHand() throws {
        let maximum = try #require(MaximumHeartRate(tested: 160))
        let men = try #require(HeartRateReserve(resting: 60, maximum: maximum, sex: .male))
        let women = try #require(HeartRateReserve(resting: 60, maximum: maximum, sex: .female))
        let unknown = try #require(HeartRateReserve(resting: 60, maximum: maximum, sex: nil))
        // 60 x 0.6 x 0.64 x e^1.152 and 60 x 0.6 x 0.86 x e^1.002.
        #expect(abs(60 * men.trimpPerMinute(at: 120) - 72.91) < 0.01)
        #expect(abs(60 * women.trimpPerMinute(at: 120) - 84.33) < 0.01)
        #expect(unknown.trimpPerMinute(at: 120) == men.trimpPerMinute(at: 120))
        #expect(abs(men.trimpPerMinute(at: 140) / men.trimpPerMinute(at: 110) - 2.85) < 0.01)
    }
}
