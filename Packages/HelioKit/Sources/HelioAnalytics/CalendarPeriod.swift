/// A week from Monday, a calendar month or a calendar year, around one day. Counted in local days, so a change of the
/// clock moves no border.
public struct CalendarPeriod: Hashable, Sendable {
    public enum Unit: CaseIterable, Sendable {
        case week, month, year
    }

    public let unit: Unit
    /// Any day of the period. It stays when the unit changes.
    public let anchor: DayNumber

    public init(_ unit: Unit, containing anchor: DayNumber) {
        self.unit = unit
        self.anchor = anchor
    }

    public var days: ClosedRange<DayNumber> {
        let (year, month) = (anchor.year, anchor.month)
        switch unit {
        case .week:
            let monday = anchor - anchor.weekday
            return monday...monday + 6
        case .month:
            let next =
                month == 12
                ? DayNumber(year: year + 1, month: 1, day: 1)
                : DayNumber(year: year, month: month + 1, day: 1)
            return DayNumber(year: year, month: month, day: 1)...next - 1
        case .year:
            return DayNumber(year: year, month: 1, day: 1)...DayNumber(year: year, month: 12, day: 31)
        }
    }

    /// Days in it.
    public var length: Int { days.upperBound.rawValue - days.lowerBound.rawValue + 1 }

    /// The period before (-1) or after (1). It keeps `today` as its day when it has it, else its last day.
    public func moved(by steps: Int, today: DayNumber) -> CalendarPeriod {
        var period = self
        for _ in 0..<abs(steps) {
            let days = period.days
            period = CalendarPeriod(unit, containing: steps < 0 ? days.lowerBound - 1 : days.upperBound + 1)
        }
        let days = period.days
        return CalendarPeriod(unit, containing: days.contains(today) ? today : days.upperBound)
    }

    /// What to compare with: all of the period before, or, while this one runs, as many of its first days as have passed
    /// of this one up to `last`. Nil when none has.
    public func comparisonDays(today: DayNumber, upTo last: DayNumber) -> ClosedRange<DayNumber>? {
        let previous = moved(by: -1, today: today).days
        guard days.contains(today) else { return previous }
        let passed = last.rawValue - days.lowerBound.rawValue + 1
        guard passed > 0 else { return nil }
        return previous.lowerBound...min(previous.lowerBound + (passed - 1), previous.upperBound)
    }

    /// The same day seen as another unit.
    public func changed(to unit: Unit) -> CalendarPeriod { CalendarPeriod(unit, containing: anchor) }
}

extension DayNumber {
    /// 0 is Monday. 1970-01-01 was a Thursday.
    public var weekday: Int { ((rawValue + 3) % 7 + 7) % 7 }

    public var year: Int { civil.year }
    public var month: Int { civil.month }
    public var day: Int { civil.day }

    /// The inverse of `init(year:month:day:)`.
    private var civil: (year: Int, month: Int, day: Int) {
        let days = rawValue + 719_468
        let era = (days >= 0 ? days : days - 146_096) / 146_097
        let dayOfEra = days - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let marchMonth = (5 * dayOfYear + 2) / 153
        let month = marchMonth < 10 ? marchMonth + 3 : marchMonth - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * marchMonth + 2) / 5 + 1)
    }
}
