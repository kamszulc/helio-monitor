import Charts
import HelioAnalytics
import HelioLanguage
import SwiftUI

/// One measure over one period; a touch picks a point.
struct TrendPlot: View {
    let series: TrendSeries
    let period: CalendarPeriod
    let today: DayNumber
    /// The first day of a point. Stays after the finger is gone.
    @Binding var chosen: DayNumber?

    var body: some View {
        let points = series.points(in: period)
        Chart {
            if let norm = series.norm {
                RectangleMark(
                    xStart: .value(localized(.Common.chartMarkFrom), edges.lowerBound),
                    xEnd: .value(localized(.Common.chartMarkTo), edges.upperBound),
                    yStart: .value(localized(.Common.chartMarkNormLow), norm.lowerBound),
                    yEnd: .value(localized(.Common.chartMarkNormHigh), norm.upperBound)
                )
                .foregroundStyle(DS.Palette.norm)
                .accessibilityHidden(true)
                NormEdges(range: norm)
            }
            if series.kind == .form {
                RuleMark(y: .value("zero", 0))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .lineStyle(StrokeStyle(lineWidth: DS.Size.hairline))
                    .accessibilityHidden(true)
            }
            if let chosen, let point = points.first(where: { $0.day == chosen }) {
                RuleMark(x: .value(localized(.Common.chartMarkSelected), point.date))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .lineStyle(StrokeStyle(lineWidth: DS.Size.hairline))
                    .accessibilityHidden(true)
            }
            if series.kind.isTotal { bars(points) } else { lines(points) }
            // The value of the newest point, or of the touched one, written on the chart.
            if let point = points.first(where: { $0.day == chosen }) ?? points.last(where: { $0.value != nil }),
                let value = point.value
            {
                ValueLabel(date: point.date, value: value, text: series.kind.text(value))
            }
        }
        // Room for the last point, which would be cut in half.
        .chartXScale(domain: edges, range: .plotDimension(endPadding: DS.Size.tracePoint))
        .chartYScale(domain: scale)
        .chartReading { choose($0, of: points) }
        .chartXAxis { dates }
        .chartYAxis { values }
        .frame(height: DS.Size.chart)
        // The numbers are in the reading above; larger labels would leave no room for the chart.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityLabel(localized(.Common.chartLabel(title: series.kind.title)))
        .accessibilityIdentifier("trend-chart")
    }

    private func choose(_ date: Date, of points: [TrendDay]) {
        let day = DayClock().day(of: date)
        chosen = (points.last { $0.day <= day } ?? points.first)?.day
    }

    // MARK: - Marks

    @ChartContentBuilder private func bars(_ points: [TrendDay]) -> some ChartContent {
        ForEach(points) { point in
            if let value = point.value {
                if value > 0 {
                    bar(point, value)
                        .foregroundStyle(tint.opacity(point.isPartial ? DS.Opacity.context : 1))
                        .accessibilityLabel(name(point))
                        .accessibilityValue(series.kind.reading(value).spoken)
                } else {
                    // A measured 0 has no height; without a mark it would look like a day without data.
                    mark(point, value)
                }
            }
        }
    }

    @ChartContentBuilder private func bar(_ point: TrendDay, _ value: Double) -> some ChartContent {
        if period.unit == .year {
            // A week is narrow on a year; the gap keeps the bars apart.
            let half = 2.5 * 86_400
            RectangleMark(
                xStart: .value(localized(.Common.chartMarkFrom), point.date.addingTimeInterval(-half)),
                xEnd: .value(localized(.Common.chartMarkTo), point.date.addingTimeInterval(half)),
                yStart: .value("zero", 0), yEnd: .value(series.kind.title, value))
        } else {
            BarMark(
                x: .value(localized(.Common.chartMarkDate), point.date, unit: .day), y: .value(series.kind.title, value)
            )
        }
    }

    @ChartContentBuilder private func lines(_ points: [TrendDay]) -> some ChartContent {
        ForEach(points.split { $0.fullValue == nil }.map(Array.init), id: \.first?.day) { run in
            ForEach(run) { point in
                LineMark(
                    x: .value(localized(.Common.chartMarkDate), point.date),
                    y: .value(series.kind.title, point.value ?? .nan),
                    series: .value(localized(.Common.chartMarkSegment), run.first?.day.rawValue ?? 0)
                )
                .foregroundStyle(tint)
                .lineStyle(StrokeStyle(lineWidth: DS.Size.chartLine, lineCap: .round, lineJoin: .round))
                .accessibilityLabel(name(point))
                .accessibilityValue(point.value.map { series.kind.reading($0).spoken } ?? "")
            }
        }
        ForEach(marked(points)) { point in
            if let value = point.value { mark(point, value) }
        }
    }

    private func mark(_ point: TrendDay, _ value: Double) -> some ChartContent {
        PointMark(x: .value(localized(.Common.chartMarkDate), point.date), y: .value(series.kind.title, value))
            .symbolSize(point.day == chosen ? DS.Size.chartPointChosen : DS.Size.chartPoint)
            .foregroundStyle(tint.opacity(point.isPartial && point.day != chosen ? DS.Opacity.context : 1))
            .accessibilityLabel(name(point))
            .accessibilityValue(series.kind.reading(value).spoken)
    }

    /// A line already shows most points. Dots are for a week, the chosen and the newest one, and for those that no
    /// line reaches.
    private func marked(_ points: [TrendDay]) -> [TrendDay] {
        let newest = points.last { $0.value != nil }?.day
        return points.indices.filter { index in
            let point = points[index]
            guard point.value != nil else { return false }
            if period.unit == .week || point.day == chosen || point.day == newest || point.isPartial { return true }
            return (index == 0 || points[index - 1].fullValue == nil)
                && (index == points.count - 1 || points[index + 1].fullValue == nil)
        }
        .map { points[$0] }
    }

    private func name(_ point: TrendDay) -> String {
        period.unit == .year
            ? PeriodText.title(CalendarPeriod(.week, containing: point.day), today: today)
            : Wording.day(point.date, today: today)
    }

    // MARK: - Axes

    @AxisContentBuilder private var dates: some AxisContent {
        AxisMarks(values: axisDays.map(DayClock().noon)) { mark in
            if period.unit != .week { AxisGridLine().foregroundStyle(DS.Palette.line) }
            AxisValueLabel(anchor: period.unit == .week ? .top : .topLeading) {
                if let date = mark.as(Date.self) {
                    Text(label(DayClock().day(of: date))).foregroundStyle(DS.Palette.textSecondary)
                }
            }
        }
    }

    private var axisDays: [DayNumber] {
        let first = period.days.lowerBound
        return switch period.unit {
        case .week: (0..<7).map { first + $0 }
        // The last week of the month would have no room for its label.
        case .month: [0, 7, 14, 21].map { first + $0 }
        case .year: [1, 3, 5, 7, 9, 11].map { DayNumber(year: first.year, month: $0, day: 1) }
        }
    }

    private func label(_ day: DayNumber) -> String {
        switch period.unit {
        case .week:
            localized(
                [
                    LocalizedStringResource.Trends.weekdayMonday, .Trends.weekdayTuesday, .Trends.weekdayWednesday,
                    .Trends.weekdayThursday, .Trends.weekdayFriday, .Trends.weekdaySaturday, .Trends.weekdaySunday,
                ][day.weekday])
        case .month: "\(day.day)"
        case .year: PeriodText.shortMonth(day.month)
        }
    }

    private var values: some AxisContent {
        AxisMarks(values: series.kind.isScore ? .stride(by: 25) : .automatic(desiredCount: 4)) { mark in
            AxisGridLine().foregroundStyle(DS.Palette.line)
            AxisValueLabel {
                if let value = mark.as(Double.self) {
                    Text(Wording.axis(value) + (series.kind.isPercent ? "%" : ""))
                        .foregroundStyle(DS.Palette.textSecondary)
                }
            }
        }
    }

    private var tint: Color { series.kind.tint.color }

    /// The whole period, also the part of it that has not come yet.
    private var edges: ClosedRange<Date> {
        let clock = DayClock()
        return clock.start(of: period.days.lowerBound)...clock.start(of: period.days.upperBound + 1)
    }

    var scale: ClosedRange<Double> {
        if series.kind.isScore { return series.kind.limits }
        let all =
            series.points(in: period).compactMap(\.value) + (series.norm.map { [$0.lowerBound, $0.upperBound] } ?? [])
        let low = series.kind.isTotal ? 0 : series.kind == .form ? min(all.min() ?? 0, 0) : all.min() ?? 0
        let high = series.kind == .form ? max(all.max() ?? 0, 0) : all.max() ?? 0
        let margin = max((high - low) * 0.15, 0.5)
        let limits = series.kind.limits
        return max(series.kind.isTotal ? 0 : low - margin, limits.lowerBound)...min(high + margin, limits.upperBound)
    }
}

/// A period as a small picture without numbers, for the list of measures. Drawn at once instead of with
/// Charts: there are twelve of them on a screen that scrolls.
struct TrendTrace: View {
    let series: TrendSeries
    let period: CalendarPeriod

    var body: some View {
        Canvas { context, size in
            let shown = series.points(in: period)
            let days = period.days
            // A point of a year stands for a week.
            let width = period.unit == .year ? 7.0 : 1
            let values = shown.compactMap(\.value)
            guard let low = values.min(), let high = values.max() else { return }
            let bottom = series.kind.isTotal ? 0 : min(low, series.norm?.lowerBound ?? low)
            let top = max(high, series.norm?.upperBound ?? high)
            let inset = DS.Size.tracePoint / 2
            // Room at the sides for the newest point, which would be cut in half.
            let side = series.kind.isTotal ? 0 : inset
            let step = (size.width - 2 * side) / CGFloat(days.upperBound.rawValue - days.lowerBound.rawValue + 1)
            func x(_ day: TrendDay) -> CGFloat {
                side + (CGFloat(day.day.rawValue - days.lowerBound.rawValue) + width / 2) * step
            }
            func y(_ value: Double) -> CGFloat {
                let share = top > bottom ? (value - bottom) / (top - bottom) : 0.5
                return inset + (size.height - 2 * inset) * (1 - share)
            }
            let tint = series.kind.tint.color
            if let norm = series.norm {
                let band = CGRect(
                    x: 0, y: y(norm.upperBound), width: size.width, height: y(norm.lowerBound) - y(norm.upperBound))
                context.fill(Path(band), with: .color(DS.Palette.norm.color))
            }
            func dot(_ day: TrendDay, _ value: Double, opacity: Double) {
                let circle = CGRect(x: x(day) - inset, y: y(value) - inset, width: 2 * inset, height: 2 * inset)
                context.fill(Path(ellipseIn: circle), with: .color(tint.opacity(opacity)))
            }
            if series.kind.isTotal {
                for day in shown {
                    guard let value = day.value else { continue }
                    let opacity = day.isPartial ? DS.Opacity.context : 1
                    guard value > 0 else {
                        dot(day, value, opacity: opacity)
                        continue
                    }
                    let bar = CGRect(
                        x: x(day) - step * width * 0.35, y: y(value), width: step * width * 0.7,
                        height: size.height - y(value))
                    context.fill(Path(bar), with: .color(tint.opacity(opacity)))
                }
                return
            }
            for run in shown.split(whereSeparator: { $0.fullValue == nil }) {
                var line = Path()
                for (index, day) in run.enumerated() {
                    let point = CGPoint(x: x(day), y: y(day.value ?? 0))
                    if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                context.stroke(
                    line, with: .color(tint),
                    style: StrokeStyle(lineWidth: DS.Size.chartLine, lineCap: .round, lineJoin: .round))
                if run.count == 1, let day = run.first, let value = day.value { dot(day, value, opacity: 1) }
            }
            if let day = shown.last(where: { $0.value != nil }), let value = day.value {
                dot(day, value, opacity: day.isPartial ? DS.Opacity.context : 1)
            }
        }
        .frame(height: DS.Size.trace)
        .accessibilityHidden(true)
    }
}
