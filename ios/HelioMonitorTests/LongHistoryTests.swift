import Foundation
import HelioAnalytics
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor

extension DemoScenario {
    /// All but the two years: they take a million minutes to make and their last months are those of a good night.
    /// `LongHistoryTests` looks at them.
    static let recentCases = allCases.filter { $0 != .twoYears }
}

private let warsaw = TimeZone(identifier: "Europe/Warsaw")!
private let clock = DayClock(timeZone: warsaw)
/// 2026-12-10, 9:41 in Warsaw.
private let morning = Date(timeIntervalSince1970: 1_796_892_060)
private let today = DayNumber(year: 2026, month: 12, day: 10)

/// Two years of data, made once.
private enum TwoYears {
    static let data = Task { try await AppData.demo(DemoData(.twoYears, now: morning, timeZone: warsaw)) }
}

@Suite(.timeLimit(.minutes(5))) struct LongHistoryTests {
    @Test func everyMonthCanBeReachedWithArrowsAlsoThroughEmptyOnes() async throws {
        let data = try await TwoYears.data.value
        let workouts = try await WorkoutHistory.load(from: data, timeZone: warsaw)
        let history = try await TrendHistory.load(
            from: data.database, now: morning, shownDays: nil, timeZone: warsaw)
        let first = try #require(try await data.database.firstDataDay().map(DayNumber.init))
        #expect(history.earliest == first)
        #expect(today - 731...today - 729 ~= first)

        for unit in CalendarPeriod.Unit.allCases {
            var period = CalendarPeriod(unit, containing: today)
            var seen = [period]
            while period.canMove(by: -1, today: today, earliest: first) {
                period = period.moved(by: -1, today: today)
                seen.append(period)
            }
            #expect(period.days.contains(first))
            // Together they show every training once.
            var found = 0
            for period in seen {
                found += try await WorkoutHistory.load(from: data, days: period.days, timeZone: warsaw).entries.count
            }
            #expect(found == workouts.entries.count, "\(unit)")
            if unit == .month {
                let empty = seen.filter { period in !workouts.entries.contains { period.days.contains($0.day) } }
                #expect(!empty.isEmpty)
                #expect(empty.contains { history.series(.sleep).summary(in: $0.days) == nil })
            }
        }
        // A year ago and more there are trends too.
        for kind in TrendKind.allCases {
            let old = history.series(kind).days(in: today - 700...today - 500)
            #expect(old.count == 201)
            #expect(old.contains { $0.fullValue != nil }, "\(kind)")
        }
    }

    @Test func oldNightsAndTheirMeasurementsAreThere() async throws {
        let data = try await TwoYears.data.value
        let sleep = try await SleepHistory.load(from: data, timeZone: warsaw)
        #expect(sleep.days.count > 720)
        let old = CalendarDay(today - 600)
        let night = sleep.night(on: old)
        #expect(night.stages != nil && night.vitals != nil && night.usualSleep != nil)
        #expect(!night.isToday)
        let measured = try await DayMeasurements.load(.hrv, on: today - 600, from: data.database, timeZone: warsaw)
        #expect(!measured.sections.isEmpty)
    }

    @Test(.language(.polish)) func storedDataSaysSinceWhen() async throws {
        let data = try await TwoYears.data.value
        let stored = try #require(try await StoredData.load(from: data))
        #expect(stored.sinceText.hasSuffix(" grudnia 2024"))
        #expect(stored.workoutCount == (try await WorkoutHistory.load(from: data).entries.count))
        #expect(stored.workoutCount > 200)
        #expect(try await StoredData.load(from: .empty()) == nil)
    }

    /// Generous limits for a slow, busy machine without optimisation: they only catch something that grows out of hand.
    @Test func readingTwoYearsIsQuick() async throws {
        let data = try await TwoYears.data.value
        func time(_ name: String, _ limit: Duration, _ work: () async throws -> Void) async rethrows {
            let start = ContinuousClock.now
            try await work()
            let spent = ContinuousClock.now - start
            print("LONG HISTORY \(name): \(spent / .milliseconds(1)) ms")
            #expect(spent < limit, "\(name)")
        }
        let month = CalendarPeriod(.month, containing: today - 600).days
        try await time("list of a month", .seconds(1)) {
            _ = try await WorkoutHistory.load(from: data, days: month, timeZone: warsaw)
        }
        try await time("list of everything", .seconds(5)) {
            _ = try await WorkoutHistory.load(from: data, timeZone: warsaw)
        }
        try await time("trends", .seconds(10)) {
            _ = try await TrendHistory.load(from: data.database, now: morning, shownDays: nil, timeZone: warsaw)
        }
        try await time("nights", .seconds(5)) { _ = try await SleepHistory.load(from: data, timeZone: warsaw) }
        try await time("results, nothing new", .seconds(1)) {
            try await data.database.updateDailyResults(now: morning, timeZone: warsaw)
        }
    }

    // MARK: Choosing a period

    @Test func theChooserOffersEveryMonthWithDataAndNoOther() {
        let choice = PeriodChoice(earliest: DayNumber(year: 2024, month: 11, day: 20), today: today)
        #expect(choice.years == [2026, 2025, 2024])
        #expect(!choice.contains(month: 10, of: 2024) && choice.contains(month: 11, of: 2024))
        #expect((1...12).allSatisfy { choice.contains(month: $0, of: 2025) })
        #expect(choice.contains(month: 12, of: 2026))
        #expect(!PeriodChoice(earliest: today, today: DayNumber(year: 2026, month: 11, day: 30)).isWorthwhile)
        #expect(!PeriodChoice(earliest: today - 9, today: today).isWorthwhile)
        #expect(PeriodChoice(earliest: today - 10, today: today).isWorthwhile)

        // The same as arriving there with the arrows.
        let arrows = CalendarPeriod(.month, containing: today).moved(by: -13, today: today)
        #expect(PeriodChoice.period(month: 11, of: 2025, today: today) == arrows)
        #expect(PeriodChoice.period(month: 12, of: 2026, today: today).anchor == today)
        #expect(
            PeriodChoice.period(year: 2025, today: today)
                == CalendarPeriod(.year, containing: today).moved(by: -1, today: today))
    }

    @Test(.language(.polish)) func datesOfAnotherYearSayIt() {
        let old = clock.noon(of: today - 365)
        #expect(Wording.day(old, today: today, timeZone: warsaw) == "środa, 10 grudnia 2025")
        #expect(Wording.day(clock.noon(of: today), today: today, timeZone: warsaw) == "czwartek, 10 grudnia")
        #expect(Wording.moment(old, now: morning, timeZone: warsaw) == "10 grudnia 2025 o 12:00")
        #expect(Wording.moment(morning - 5 * 86_400, now: morning, timeZone: warsaw) == "5 grudnia o 9:41")
        #expect(
            Wording.days(clock.noon(of: today - 371), old, today: today, timeZone: warsaw) == "4 gru – 10 gru 2025")
    }

    /// Without a night the strap's own resting heart rate, which it remembers longer, stands in and says so.
    @Test func restingHeartRateOfTheStrapFillsDaysWithoutANight() async throws {
        let demo = try await AppData.demo(DemoData(.fiveNights, now: morning, timeZone: warsaw))
        let old = today - 100
        let noon = Int(clock.noon(of: old).timeIntervalSince1970)
        let start = HistoryTime(epochSeconds: noon, timeZone: warsaw)
        try await demo.database.save(
            ParsedHistory(
                records: .restingHeartRate([DailyHeartRate(time: noon, utcOffset: 3600, heartRate: 57)]),
                nextCursor: nil, skippedRecords: 0, droppedBytes: 0),
            from: HistoryChunk(type: .restingHeartRate, firstRecordTime: start, payload: []), timeZone: warsaw)
        try await demo.database.updateDailyResults(now: morning, timeZone: warsaw)
        let history = try await TrendHistory.load(
            from: demo.database, now: morning, shownDays: nil, timeZone: warsaw)
        #expect(history.earliest == old)
        let day = try #require(history.series(.restingHeartRate).day(old))
        #expect(day.fullValue == 57 && day.note != nil)
        #expect(history.series(.hrv).day(old)?.value == nil)
        let newest = try #require(history.series(.restingHeartRate).day(today))
        #expect(newest.note == nil)
        #expect(
            newest.value
                == (try await demo.database.nights(in: CalendarDay(today)...CalendarDay(today)))
                .values.first?.restingHeartRate)
    }

    // MARK: Layout

    @MainActor @Test func newPartsFit() {
        let choice = PeriodChoice(earliest: today - 730, today: today)
        let stored = StoredData(since: CalendarDay(today - 730), workoutCount: 1234)
        for size in [DynamicTypeSize.large, .accessibility5] {
            for width in [CGFloat(375), 440] {
                let available = width - 2 * DS.Spacing.screen
                let views: [(String, AnyView)] = [
                    (
                        "chooser",
                        AnyView(
                            PeriodChooserList(
                                period: CalendarPeriod(.month, containing: today), choice: choice, choose: { _ in }))
                    ),
                    (
                        "picker",
                        AnyView(
                            CalendarPeriodPicker(
                                period: .constant(
                                    CalendarPeriod(.week, containing: DayNumber(year: 2026, month: 1, day: 1))),
                                today: today, earliest: today - 730))
                    ),
                    ("stored", AnyView(VStack { StoredDataSection(stored: stored) })),
                ]
                for (name, view) in views {
                    let controller = UIHostingController(rootView: view.dynamicTypeSize(size))
                    let fitted = controller.sizeThatFits(in: CGSize(width: available, height: 20_000))
                    #expect(fitted.width <= available + 0.5 && fitted.height > 0, "\(name) \(width) \(size)")
                }
            }
        }
    }
}
