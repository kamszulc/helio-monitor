import Foundation
import HelioAnalytics
import HelioDemo
import HelioLanguage
import HelioProtocol
import HelioStore
import Testing

@testable import HelioMonitor

/// "Dziś", "Sen", "Trendy" and the profile in English: whole sentences with plurals and dates, and nothing Polish left.
@Suite(.timeLimit(.minutes(1))) struct EnglishScreenTests {
    /// 2026-12-10, 9:41 in Warsaw.
    private static let now = Date(timeIntervalSince1970: 1_796_892_060)
    private static let warsaw = TimeZone(identifier: "Europe/Warsaw") ?? .gmt

    private static func night(_ day: Int, month: Int = 12, today: Int = 2026) -> String {
        SleepText.night(
            CalendarDay(year: 2026, month: month, day: day), today: CalendarDay(year: today, month: 12, day: 31))
    }

    @Test(.language(.english)) func englishPluralsAndSentences() {
        #expect(localized(.Today.basisNights(count: 1)) == "Compared with 1 earlier night.")
        #expect(localized(.Today.basisNights(count: 5)) == "Compared with 5 earlier nights.")
        #expect(localized(.Sleep.stripLast(count: 7)) == "Last 7 nights")
        #expect(localized(.Trends.statusOfDays(count: 1)) == "1 day")
        #expect(
            localized(.Trends.noteMissingHeartRate(count: 1))
                == "Heart rate is missing for 1 workout minute, so the load is understated.")
        #expect(localized(.Today.partPoints(count: 1)) == "1 pt")
        #expect(localized(.Trends.comparisonPoints(count: 3)) == "3 pts")
    }

    @Test(.language(.polish)) func polishSentencesAreAsBefore() {
        #expect(localized(.Today.basisNights(count: 1)) == "Porównanie z 1 wcześniejszą nocą.")
        #expect(localized(.Today.basisNights(count: 5)) == "Porównanie z 5 wcześniejszymi nocami.")
        #expect(localized(.Trends.statusOfDays(count: 1)) == "1 dnia")
        #expect(localized(.Today.measureRecovery).hasSuffix("w skali 0–100%."))
        #expect(localized(.Today.detailAtLeast(percent: 40)) == "co najmniej 40%")
        #expect(Self.night(10) == "Noc z 9 na 10 grudnia")
        #expect(Self.night(1) == "Noc z 30 listopada na 1 grudnia")
    }

    /// "Garmin and Zepp call it Body Battery" says nothing under the title "Body battery".
    @Test(.language(.polish)) func theNameOthersUseOnlyWhenItIsAnother() {
        #expect(Indicator.energy.note.hasPrefix("U Garmina i w Zepp to Body Battery."))
        Language.$current.withValue(.english) {
            #expect(Indicator.energy.note == "This is an estimate, not a medical device.")
        }
    }

    /// The columns of the export carry the names of the charts, in both languages.
    @Test(arguments: [Language.polish, .english]) func theExportUsesTheNamesOfTheScreens(_ language: Language) {
        Language.$current.withValue(language) {
            for kind in TrendKind.allCases {
                #expect(kind.column.localizedCaseInsensitiveContains(kind.title), "\(kind.column): \(kind.title)")
            }
        }
    }

    @Test(.language(.english)) func englishDates() {
        #expect(Self.night(10) == "Night of Dec 9 to Dec 10")
        #expect(Self.night(1) == "Night of Nov 30 to Dec 1")
        #expect(Self.night(10, today: 2027) == "Night of Dec 9 to Dec 10, 2026")
    }

    /// Everything the three tabs work out from a sample history, with no Polish letter in it.
    @Test(.language(.english), arguments: [DemoScenario.goodNight, .weakNight, .firstDay])
    func nothingPolishIsLeft(_ scenario: DemoScenario) async throws {
        let database = try await DemoData(scenario, now: Self.now, timeZone: Self.warsaw).makeDatabase()
        let day = try await TodayDay.load(from: database, now: Self.now, timeZone: Self.warsaw)
        var texts = [day.title, day.readinessMessage, day.recovery?.sentence, day.recovery?.calculation]
        texts += day.recovery?.basis ?? []
        texts +=
            day.recovery?.contributors.flatMap { [$0.kind.title, $0.note, $0.usualText, $0.accessibilityText] } ?? []
        texts += day.norms.values.map { $0 }
        texts += day.readings.values.map(\.footnote)
        for indicator in Indicator.allCases {
            texts += [indicator.title, indicator.explanation] + indicator.method
            texts += day.indicators.parts(indicator).flatMap { [$0.title, $0.value] }
        }
        texts += [day.indicators.loadFocus?.summary, day.indicators.vo2Max?.sourceText]

        let history = try await TrendHistory.load(from: database, now: Self.now, timeZone: Self.warsaw)
        let month = CalendarPeriod(.month, containing: history.today)
        for kind in TrendKind.allCases {
            let series = history.series(kind)
            texts += [kind.title, kind.group.title, kind.explanation, kind.column, kind.axisUnit]
            texts += [series.comparison(of: month, today: history.today)]
            texts += series.days.map(\.note)
            let measured = try await DayMeasurements.load(
                kind, on: history.today, from: database, timeZone: Self.warsaw)
            // The stages of a night come from the Sleep catalog too, the workouts are not on these screens.
            texts += measured.sections.flatMap { [$0.title, $0.note] + $0.rows.flatMap { [$0.title, $0.value] } }
        }

        let polish = CharacterSet(charactersIn: "ąćęłńóśźżĄĆĘŁŃÓŚŹŻ")
        let left = Set(texts.compactMap(\.self).filter { $0.rangeOfCharacter(from: polish) != nil })
        #expect(left.isEmpty, "\(left.sorted())")
    }
}
