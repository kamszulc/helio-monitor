import Foundation
import HelioAnalytics
import HelioDemo
import HelioLanguage
import Testing

@testable import HelioMonitor

/// The scheme runs the app and its tests in Polish, and `scripts/verify.sh` can run them again in English. A test of
/// words therefore says its language with `.language(_)`.
struct LanguageTests {
    private static let warsaw = TimeZone(identifier: "Europe/Warsaw")!
    /// 2026-12-10, 9:41.
    private static let now = Date(timeIntervalSince1970: 1_796_892_060)
    private static let today = DayNumber(year: 2026, month: 12, day: 10)

    private func moment(_ hoursAgo: Double) -> String {
        Wording.moment(Self.now - hoursAgo * 3600, now: Self.now, timeZone: Self.warsaw)
    }

    private func week(_ year: Int, _ month: Int, _ day: Int) -> String {
        PeriodText.title(
            CalendarPeriod(.week, containing: DayNumber(year: year, month: month, day: day)), today: Self.today)
    }

    // MARK: - Which language

    @Test func theSystemChoosesAmongTheLanguagesOfTheApp() {
        #expect(Bundle.main.developmentLocalization == "en")
        #expect(Set(Bundle.main.localizations).subtracting(["Base"]) == ["en", "pl"])
        func chosen(_ phone: String...) -> String? {
            Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: phone).first
        }
        #expect(chosen("pl-PL") == "pl")
        #expect(chosen("en-GB") == "en")
        let isPolish = Bundle.main.preferredLocalizations.first == "pl"
        #expect(Language.current.locale.language.languageCode == (isPolish ? .polish : .english))
    }

    @Test func permissionsAreAskedForInBothLanguages() throws {
        func text(_ key: String, _ language: String) throws -> String {
            let folder = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let table = try #require(NSDictionary(contentsOf: folder.appending(path: "InfoPlist.strings")))
            return try #require(table[key] as? String)
        }
        let info = try #require(Bundle.main.infoDictionary)
        let keys = info.keys.filter { $0.hasSuffix("UsageDescription") }
        #expect(keys.count == 3)
        for key in keys {
            // The plist itself is in English, for any other language.
            #expect(try text(key, "en") == info[key] as? String)
            #expect(try text(key, "pl") != text(key, "en"))
        }
    }

    // MARK: - Plural forms

    @Test(.language(.polish)) func polishPlurals() {
        #expect(
            [0, 1, 2, 5, 12, 22, 60].map { localized(.Common.countNights(count: $0)) }
                == ["0 nocy", "1 noc", "2 noce", "5 nocy", "12 nocy", "22 noce", "60 nocy"])
        #expect(localized(.Common.recoveryDays(count: 14)) == "14 dni, 0–100%")
    }

    @Test(.language(.english)) func englishPlurals() {
        #expect(
            [0, 1, 2, 21].map { localized(.Common.countNights(count: $0)) }
                == ["0 nights", "1 night", "2 nights", "21 nights"])
        #expect(localized(.Common.recoveryDays(count: 14)) == "14 days, 0–100%")
        #expect(DemoScenario.goodNight.title == "Good night's sleep")
    }

    // MARK: - Dates, hours, numbers

    @Test(.language(.polish)) func polishDates() {
        #expect([1, 10, 72].map(moment) == ["dziś o 8:41", "wczoraj o 23:41", "7 grudnia o 9:41"])
        #expect(Wording.time(secondOfDay: 14 * 3600 + 5 * 60) == "14:05")
        #expect(week(2026, 12, 16) == "14–20 grudnia")
        #expect(week(2025, 12, 16) == "15–21 grudnia 2025")
        #expect(week(2026, 12, 2) == "30 listopada – 6 grudnia")
        #expect(week(2025, 12, 31) == "29 grudnia 2025 – 4 stycznia 2026")
        #expect(PeriodText.title(CalendarPeriod(.month, containing: Self.today), today: Self.today) == "Grudzień 2026")
        #expect([1, 10, 12].map(PeriodText.shortMonth) == ["sty", "paź", "gru"])
        #expect(PeriodText.dayOfYear(Self.today) == "10 grudnia 2026")
        #expect(
            PeriodText.within(CalendarPeriod(.week, containing: Self.today), today: Self.today) == "w tym tygodniu")
    }

    @Test(.language(.english)) func englishDates() {
        // The system puts a narrow no-break space before AM.
        #expect(
            [1, 10, 72].map { moment($0).replacing("\u{202F}", with: " ") }
                == ["today at 8:41 AM", "yesterday at 11:41 PM", "December 7 at 9:41 AM"])
        #expect(
            Wording.time(secondOfDay: 14 * 3600 + 5 * 60).replacing("\u{202F}", with: " ") == "2:05 PM")
        #expect(Wording.day(Self.now, timeZone: Self.warsaw) == "Thursday, December 10")
        #expect(
            Wording.days(Self.now - 29 * 86_400, Self.now, timeZone: Self.warsaw) == "Nov 11 – Dec 10")
        #expect(week(2026, 12, 16) == "December 14 – 20")
        #expect(week(2025, 12, 31) == "December 29, 2025 – January 4, 2026")
        #expect(PeriodText.title(CalendarPeriod(.month, containing: Self.today), today: Self.today) == "December 2026")
        #expect([1, 10, 12].map(PeriodText.shortMonth) == ["Jan", "Oct", "Dec"])
        #expect(
            PeriodText.within(CalendarPeriod(.week, containing: Self.today - 7), today: Self.today)
                == "in the selected week")
    }

    /// An English phone keeps the clock of its region.
    @Test(.language(Language(locale: Locale(identifier: "en_GB")))) func britishDates() {
        #expect([1, 10, 72].map(moment) == ["today at 8:41", "yesterday at 23:41", "7 December at 9:41"])
        #expect(localized(.Common.countNights(count: 1)) == "1 night")
    }

    @Test(.language(.english)) func englishNumbers() {
        #expect(Wording.decimal(14.23) == "14.2")
        #expect(Wording.signed(-1.2) == "−1.2")
        #expect(Wording.axis(10_000) == "10,000")
        #expect(Measure.steps.text(8_214) == "8,214")
        #expect(Measure.sleep.text(430...480) == "7 h 10 min to 8 h")
        #expect(Measure.restingHeartRate.text(52) == "52 bpm")
    }

    // MARK: - VoiceOver

    @Test(.language(.polish)) func polishVoiceOver() {
        #expect(Wording.spoken("zwykle 41–55 ms, 62%") == "zwykle 41 do 55 ms, 62 procent")
        #expect(Measure.restingHeartRate.reading(1).spoken == "1 uderzenie na minutę")
        #expect(Measure.restingHeartRate.reading(52).spoken == "52 uderzenia na minutę")
        #expect(Measure.restingHeartRate.reading(55).spoken == "55 uderzeń na minutę")
        #expect(Measure.respiration.reading(14.2).spoken == "14,2 oddechu na minutę")
    }

    @MainActor @Test(.language(.english)) func englishVoiceOver() {
        #expect(Wording.spoken("41–55 ms, 62%") == "41 to 55 ms, 62 percent")
        let hrv = Measure.hrv.reading(62, norm: 41...55)
        #expect(Measure.hrv.accessibilityText(for: hrv) == "HRV, 62 milliseconds, above usual")
        let sleep = Measure.sleep.reading(421, norm: 410...480)
        #expect(Measure.sleep.accessibilityText(for: sleep) == "Sleep, 7 hours 1 minute, as usual")
        #expect(Measure.restingHeartRate.reading(1).spoken == "1 beat per minute")
        #expect(
            MeasureReading.skinTemperatureChange(-0.3, spread: 0.2).spoken == "0.3 degrees lower than usual")
        #expect(Measure.recovery.accessibilityText(for: nil) == "Recovery, no data")
        let card = RecoveryCard(state: .score(78, verdict: "As usual", reason: "Reason."), history: [])
        #expect(card.accessibilityText == "Recovery 78 percent. As usual. Reason.")
        #expect(RecoveryCard.progress(nights: 2, needed: 7).hasPrefix("Nights with the strap: 2 of 7. Then"))
        #expect(RecoveryCard.progress(nights: 7, needed: 7).hasSuffix("after the next night."))
    }
}
