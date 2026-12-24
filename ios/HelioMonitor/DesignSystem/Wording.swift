import Foundation
import HelioAnalytics
import HelioLanguage

/// Dates, hours and numbers in the language of the app, for the screen and for VoiceOver. Whole texts are in the
/// string catalogs, see docs/en/ARCHITECTURE.md ("Two languages").
enum Wording {
    /// Also for `.environment(\.locale, _)` of a picker or a chart.
    static var locale: Locale { Language.current.locale }

    /// "Środa, 23 grudnia" for a date that stands alone.
    static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// VoiceOver does not say what stands between "41–55", so it gets "41 to 55", and "62%" as "62 percent".
    static func spoken(_ text: String) -> String {
        text.replacing("–", with: " \(localized(.Common.spokenRangeWord)) ")
            .replacing("%", with: " \(localized(.Common.spokenPercentWord))")
    }

    // MARK: - Numbers

    /// The one way a score or a share is written: "62%", without a space.
    static func percent(_ value: Int) -> String { "\(value)%" }

    /// "10 000", "10,000".
    static func whole(_ value: Int) -> String { value.formatted(.number.locale(locale)) }

    /// One digit after the separator: "14,2", "14.2". Never "-0,0".
    static func decimal(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        let text = abs(tenths).formatted(.number.precision(.fractionLength(1)).locale(locale))
        return tenths < 0 ? "−\(text)" : text
    }

    /// "+0,1", "−0,3", "0,0".
    static func signed(_ value: Double) -> String {
        let text = decimal(value)
        return (value * 10).rounded() > 0 ? "+\(text)" : text
    }

    /// "10 000", "7,5", "−10" next to a chart.
    static func axis(_ value: Double) -> String {
        let text = abs(value).formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return value < 0 ? "−\(text)" : text
    }

    // MARK: - Dates and hours

    /// To be narrowed down: `dateStyle().day().month(.wide)`.
    static func dateStyle(_ timeZone: TimeZone = .current) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar(timeZone), timeZone: timeZone)
    }

    /// "9:05", or "9:05 AM" where the clock has twelve hours.
    static func timeStyle(_ timeZone: TimeZone = .current) -> Date.FormatStyle {
        dateStyle(timeZone).hour(.defaultDigits(amPM: .abbreviated)).minute(.twoDigits)
    }

    static func time(_ date: Date, timeZone: TimeZone = .current) -> String { date.formatted(timeStyle(timeZone)) }

    /// "9:35" for a number of seconds since midnight.
    static func time(secondOfDay: Int) -> String {
        time(Date(timeIntervalSince1970: TimeInterval(secondOfDay)), timeZone: .gmt)
    }

    /// "dziś o 6:48", "wczoraj o 21:00", "20 grudnia o 7:15", "20 grudnia 2025 o 7:15".
    static func moment(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let time = time(date, timeZone: timeZone)
        let calendar = calendar(timeZone)
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day
        switch days {
        case 0: return localized(.Common.momentToday(time: time))
        case 1: return localized(.Common.momentYesterday(time: time))
        default:
            let isThisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            let day = dateStyle(timeZone).day().month(.wide)
            return localized(.Common.momentDay(day: date.formatted(isThisYear ? day : day.year()), time: time))
        }
    }

    /// "22 gru, 03:14:09".
    static func logTime(_ date: Date) -> String {
        let time = dateStyle().hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits).second(.twoDigits)
        return "\(date.formatted(dateStyle().day().month(.abbreviated))), \(date.formatted(time))"
    }

    /// "środa, 10 grudnia", "środa, 10 grudnia 2025".
    /// - Parameter today: The year is said when it is another one.
    static func day(_ date: Date, today: DayNumber? = nil, timeZone: TimeZone = .current) -> String {
        let style = dateStyle(timeZone).weekday(.wide).day().month(.wide)
        return date.formatted(isOtherYear(date, today, timeZone) ? style.year() : style)
    }

    /// "24 lis – 23 gru", "24 lis – 23 gru 2025".
    static func days(
        _ first: Date, _ last: Date, today: DayNumber? = nil, timeZone: TimeZone = .current
    ) -> String {
        let style = dateStyle(timeZone).day().month(.abbreviated)
        let end = isOtherYear(last, today, timeZone) ? style.year() : style
        return "\(first.formatted(style)) – \(last.formatted(end))"
    }

    private static func isOtherYear(_ date: Date, _ today: DayNumber?, _ timeZone: TimeZone) -> Bool {
        today.map { $0.year != DayClock(timeZone: timeZone).day(of: date).year } ?? false
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
