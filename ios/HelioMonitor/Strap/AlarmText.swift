import Foundation
import HelioLanguage
import HelioProtocol

/// Alarms in words.
enum AlarmText {
    static var shortDays: [String] {
        [
            localized(.Strap.dayMondayShort),
            localized(.Strap.dayTuesdayShort),
            localized(.Strap.dayWednesdayShort),
            localized(.Strap.dayThursdayShort),
            localized(.Strap.dayFridayShort),
            localized(.Strap.daySaturdayShort),
            localized(.Strap.daySundayShort),
        ]
    }
    static var longDays: [String] {
        [
            localized(.Strap.dayMonday),
            localized(.Strap.dayTuesday),
            localized(.Strap.dayWednesday),
            localized(.Strap.dayThursday),
            localized(.Strap.dayFriday),
            localized(.Strap.daySaturday),
            localized(.Strap.daySunday),
        ]
    }

    /// "6:05"; in English as the region of the phone writes it.
    static func time(_ alarm: StrapAlarm) -> String {
        guard Language.current == .polish else {
            return Wording.time(secondOfDay: alarm.hour * 3600 + alarm.minute * 60)
        }
        return "\(alarm.hour):\(alarm.minute < 10 ? "0" : "")\(alarm.minute)"
    }

    static func days(_ alarm: StrapAlarm) -> String {
        if alarm.followsWorkdayCalendar { return localized(.Strap.alarmDaysWorkdayCalendar) }
        switch alarm.days {
        case []: return alarm.ringsOnce ? localized(.Strap.alarmDaysOnce) : localized(.Strap.alarmDaysUnknown)
        case .everyDay: return localized(.Strap.alarmDaysEvery)
        case .workWeek: return localized(.Strap.alarmDaysWorkWeek)
        case .weekend: return localized(.Strap.alarmDaysWeekend)
        default: return names(alarm.days, shortDays)
        }
    }

    /// For VoiceOver, which reads "Pn" letter by letter.
    static func spoken(_ alarm: StrapAlarm) -> String {
        let isListed = days(alarm) == names(alarm.days, shortDays)
        return "\(time(alarm)), \(isListed ? names(alarm.days, longDays) : days(alarm))"
    }

    private static func names(_ days: AlarmDays, _ names: [String]) -> String {
        names.indices.filter { days.contains(.day($0)) }.map { names[$0] }.joined(separator: ", ")
    }
}
