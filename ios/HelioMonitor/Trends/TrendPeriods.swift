import HelioAnalytics
import HelioLanguage

extension TrendSeries {
    /// What the chart of a period draws: its days up to today, or in a year one average for every week.
    func points(in period: CalendarPeriod) -> [TrendDay] {
        let shown = days(in: period.days)
        guard period.unit == .year else { return Array(shown) }
        let clock = DayClock()
        var weeks: [[TrendDay]] = []
        for day in shown {
            if day.day.weekday == 0 || weeks.isEmpty { weeks.append([]) }
            weeks[weeks.count - 1].append(day)
        }
        return weeks.map { week in
            let first = week[0].day
            let values = week.compactMap(\.fullValue)
            // The middle of the week, inside the year also for the weeks it shares with another one.
            let middle = min(max(first - first.weekday + 3, period.days.lowerBound), period.days.upperBound)
            return TrendDay(
                day: first, date: clock.noon(of: middle),
                value: values.isEmpty ? nil : values.reduce(0, +) / Double(values.count))
        }
    }

    /// The average of the same part of the period before. Nil when it has no full day.
    func previousSummary(of period: CalendarPeriod, today: DayNumber) -> TrendSummary? {
        // Today counts on both sides only when it already has a full value.
        let last = day(today)?.fullValue == nil ? today - 1 : today
        return period.comparisonDays(today: today, upTo: last).flatMap { summary(in: $0) }
    }

    /// "+4 ms wobec poprzedniego miesiąca". Nil when the period itself has nothing to compare.
    func comparison(of period: CalendarPeriod, today: DayNumber) -> String? {
        guard let current = summary(in: period.days) else { return nil }
        guard let previous = previousSummary(of: period, today: today) else {
            return period.unit.noPrevious
        }
        let difference = current.average - previous.average
        // Between two percentages there are points, not percent. Blood oxygen keeps its "%".
        let inPoints = kind.isPercent && kind != .spo2
        let size =
            inPoints
            ? localized(.Trends.comparisonPoints(count: Int(abs(difference).rounded()))) : kind.text(abs(difference))
        let change =
            size == (inPoints ? localized(.Trends.comparisonPoints(count: 0)) : kind.text(0))
            ? localized(.Trends.comparisonNoChange)
            : (difference > 0 ? "+" : "−") + (size.hasPrefix("+") ? String(size.dropFirst()) : size)
        return "\(change) \(period.against(today: today))"
    }
}

extension CalendarPeriod.Unit {
    var noPrevious: String {
        switch self {
        case .week: localized(.Trends.comparisonNoPreviousWeek)
        case .month: localized(.Trends.comparisonNoPreviousMonth)
        case .year: localized(.Trends.comparisonNoPreviousYear)
        }
    }
}

extension CalendarPeriod {
    func against(today: DayNumber) -> String {
        let isSamePart = days.contains(today)
        return switch unit {
        case .week: localized(isSamePart ? .Trends.againstSamePartWeek : .Trends.againstWeek)
        case .month: localized(isSamePart ? .Trends.againstSamePartMonth : .Trends.againstMonth)
        case .year: localized(isSamePart ? .Trends.againstSamePartYear : .Trends.againstYear)
        }
    }
}
