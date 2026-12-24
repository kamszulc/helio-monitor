import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioSync

/// Polish wording for nights and lengths of time.
enum SleepText {
    /// "7 h 42 min", "35 min". The unit words are for VoiceOver.
    static func duration(_ minutes: Int) -> MeasureReading {
        let (hours, rest) = (minutes / 60, minutes % 60)
        var parts: [MeasureReading.Part] = []
        var spoken: [String] = []
        if hours > 0 {
            parts.append(.init(number: "\(hours)", unit: "h"))
            spoken.append(localized(.Common.spokenHours(count: hours)))
        }
        if rest > 0 || hours == 0 {
            parts.append(.init(number: "\(rest)", unit: "min"))
            spoken.append(localized(.Common.spokenMinutes(count: rest)))
        }
        return MeasureReading(parts: parts, spoken: spoken.joined(separator: " "))
    }

    static func shortDuration(_ minutes: Int) -> String {
        duration(minutes).parts.map { "\($0.number) \($0.unit)" }.joined(separator: " ")
    }

    /// "Noc z 22 na 23 grudnia", "Noc z 30 listopada na 1 grudnia". `day` is the one the sleep ended on.
    /// - Parameter today: The year is said when it is another one.
    static func night(_ day: CalendarDay, today: CalendarDay) -> String {
        let before = CalendarDay(DayNumber(day) - 1)
        // Polish says the month once: "z 9 na 10 grudnia". English dates name it both times, so they are short.
        let isPolish = Wording.locale.language.languageCode == .polish
        let full = isPolish ? dayStyle.day().month(.wide) : dayStyle.day().month(.abbreviated)
        let evening = isPolish && before.month == day.month ? "\(before.day)" : format(before, full)
        let morning = format(day, day.year == today.year ? full : full.year())
        return localized(.Sleep.nightTitle(evening: evening, morning: morning))
    }

    /// "śr."
    static func weekday(_ day: CalendarDay) -> String {
        format(day, dayStyle.weekday(.abbreviated))
    }

    /// "23:12"
    static func time(_ epochSeconds: Int, timeZone: TimeZone = .current) -> String {
        Wording.time(Date(timeIntervalSince1970: TimeInterval(epochSeconds)), timeZone: timeZone)
    }

    /// "23:12–7:20"
    static func times(_ start: Int, _ end: Int, timeZone: TimeZone = .current) -> String {
        "\(time(start, timeZone: timeZone))–\(time(end, timeZone: timeZone))"
    }

    /// A calendar day has no time zone, so it is formatted in the one it is turned into a date with.
    private static var dayStyle: Date.FormatStyle { Wording.dateStyle(.gmt) }

    private static func format(_ day: CalendarDay, _ style: Date.FormatStyle) -> String {
        Date(timeIntervalSince1970: TimeInterval(DayNumber(day).rawValue * 86_400)).formatted(style)
    }
}

extension SleepText {
    /// "7:12": hours and minutes where there is room for no more.
    static func clock(_ minutes: Int) -> String {
        "\(minutes / 60):" + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)"
    }
}
