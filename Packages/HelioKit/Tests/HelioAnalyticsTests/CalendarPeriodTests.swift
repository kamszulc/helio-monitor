import Testing

@testable import HelioAnalytics

@Suite struct CalendarPeriodTests {
    private func day(_ year: Int, _ month: Int, _ day: Int) -> DayNumber {
        DayNumber(year: year, month: month, day: day)
    }

    @Test func datesComeBack() {
        for raw in -800...40_000 {
            let found = DayNumber(rawValue: raw)
            #expect(day(found.year, found.month, found.day) == found)
        }
        // A Monday.
        #expect(day(2026, 12, 14).weekday == 0)
    }

    @Test func aWeekStartsOnMondayAlsoOverTheTurnOfTheYear() {
        let week = CalendarPeriod(.week, containing: day(2027, 1, 3))
        #expect(week.days == day(2026, 12, 28)...day(2027, 1, 3))
        #expect(CalendarPeriod(.week, containing: day(2026, 12, 28)).days == week.days)
        #expect(week.moved(by: 1, today: day(2027, 6, 1)).days == day(2027, 1, 4)...day(2027, 1, 10))
    }

    @Test func monthsAndYears() {
        let month = CalendarPeriod(.month, containing: day(2028, 2, 10))
        #expect(month.days == day(2028, 2, 1)...day(2028, 2, 29))
        #expect(month.changed(to: .year).days == day(2028, 1, 1)...day(2028, 12, 31))
        let january = CalendarPeriod(.month, containing: day(2027, 1, 5))
        #expect(january.moved(by: -1, today: day(2027, 1, 5)).days == day(2026, 12, 1)...day(2026, 12, 31))
    }

    /// Clocks in Poland change on 29 March and 25 October 2026: the days stay whole.
    @Test func changeOfTheClockMovesNoBorder() {
        #expect(CalendarPeriod(.month, containing: day(2026, 3, 29)).length == 31)
        #expect(CalendarPeriod(.week, containing: day(2026, 10, 25)).days == day(2026, 10, 19)...day(2026, 10, 25))
    }

    @Test func movingKeepsTodayWhereItIs() {
        let today = day(2026, 12, 16)
        let last = CalendarPeriod(.month, containing: today).moved(by: -1, today: today)
        #expect(last.anchor == day(2026, 11, 30))
        #expect(last.moved(by: 1, today: today).anchor == today)
    }

    @Test func theRunningPeriodIsComparedWithAsManyDays() {
        let today = day(2026, 3, 31)
        let march = CalendarPeriod(.month, containing: today)
        #expect(march.comparisonDays(today: today, upTo: day(2026, 3, 5)) == day(2026, 2, 1)...day(2026, 2, 5))
        // February is shorter.
        #expect(march.comparisonDays(today: today, upTo: today) == day(2026, 2, 1)...day(2026, 2, 28))
        #expect(march.comparisonDays(today: today, upTo: day(2026, 2, 28)) == nil)
        let january = CalendarPeriod(.month, containing: day(2026, 1, 9))
        #expect(january.comparisonDays(today: today, upTo: today) == day(2025, 12, 1)...day(2025, 12, 31))
    }

    @Test func calories() throws {
        let maximum = try #require(MaximumHeartRate(tested: 190))
        let reserve = try #require(HeartRateReserve(resting: 50, maximum: maximum, sex: .male))
        let person = VO2Max.Person(age: 30, sex: .male, heightCentimetres: 180, weightKilograms: 80)
        // Resting burn 1780 kcal a day; half of the reserve of 3.5 to 45 ml is 8.3 kcal a minute.
        #expect(
            CalorieEstimate.kilocalories(
                activeSeconds: 3600, averageHeartRate: 120, reserve: reserve, person: person, vo2Max: 45) == 572)
        #expect(
            CalorieEstimate.kilocalories(
                activeSeconds: 3600, averageHeartRate: 40, reserve: reserve, person: person, vo2Max: nil) == 74)
        let unknown = VO2Max.Person(age: 30, sex: .male, heightCentimetres: 180, weightKilograms: nil)
        #expect(
            CalorieEstimate.kilocalories(
                activeSeconds: 3600, averageHeartRate: 120, reserve: reserve, person: unknown, vo2Max: nil) == nil)
    }
}
