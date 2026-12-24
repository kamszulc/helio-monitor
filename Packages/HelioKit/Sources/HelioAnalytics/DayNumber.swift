/// A calendar day as the number of days since 1970-01-01, so "the last 60 nights" is plain subtraction and a
/// clock change cannot add or drop a day.
public struct DayNumber: Hashable, Comparable, Codable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Gregorian date. Years are counted from March, which puts the leap day at the end.
    public init(year: Int, month: Int, day: Int) {
        let marchYear = month > 2 ? year : year - 1
        let marchMonth = (month + 9) % 12
        let leapDays = marchYear / 4 - marchYear / 100 + marchYear / 400
        let dayOfYear = (153 * marchMonth + 2) / 5 + day - 1
        // 719 468 days from 0000-03-01 to 1970-01-01.
        rawValue = 365 * marchYear + leapDays + dayOfYear - 719_468
    }

    public static func < (a: DayNumber, b: DayNumber) -> Bool { a.rawValue < b.rawValue }

    public static func + (day: DayNumber, days: Int) -> DayNumber { DayNumber(rawValue: day.rawValue + days) }

    public static func - (day: DayNumber, days: Int) -> DayNumber { day + -days }
}
