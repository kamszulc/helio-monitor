import Charts
import HelioLanguage
import SwiftUI

struct TrendPoint: Identifiable, Equatable {
    let date: Date
    /// nil breaks the line: a gap is a gap, not 0.
    let value: Double?

    var id: Date { date }
}

/// Line of one measure with the norm band behind it.
struct TrendChart: View {
    let title: String
    let tint: ColorToken
    let symbol: String
    let points: [TrendPoint]
    var norm: ClosedRange<Double>?
    /// Without axes: a small trace inside a panel.
    var compact = false
    /// On a card of its own. The message about missing measurements always has one.
    var isCard = false
    var scale = Scale.plain(unit: "")
    /// The touched moment; it stays after the finger is gone.
    @State private var touched: Date?

    /// How the values are written and which part of the axis is shown.
    enum Scale {
        /// 0-100%, the whole of it.
        case score
        case measure(Measure)
        case plain(unit: String)
    }

    init(
        title: String, tint: ColorToken, symbol: String, points: [TrendPoint], norm: ClosedRange<Double>? = nil,
        compact: Bool = false, isCard: Bool = false, scale: Scale = .plain(unit: "")
    ) {
        (self.title, self.tint, self.symbol, self.points) = (title, tint, symbol, points)
        (self.norm, self.compact, self.isCard, self.scale) = (norm, compact, isCard, scale)
    }

    init(
        measure: Measure, points: [TrendPoint], norm: ClosedRange<Double>? = nil, compact: Bool = false,
        isCard: Bool = false
    ) {
        self.init(
            title: measure.title, tint: measure.tint, symbol: measure.symbol, points: points, norm: norm,
            compact: compact, isCard: isCard, scale: .measure(measure))
    }

    var body: some View {
        if values.isEmpty {
            SyncAwareEmptyState(
                title: localized(.Common.chartEmptyTitle),
                message: localized(.Common.chartEmptyMessage),
                symbol: symbol)
        } else if isCard {
            labelled.cardSurface()
        } else {
            labelled
        }
    }

    /// With its readout and key; a compact trace has neither.
    @ViewBuilder private var labelled: some View {
        if compact {
            chart
        } else {
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                Text(readout).footnote().fixedSize(horizontal: false, vertical: true)
                chart
                    .chartReading { touched = $0 }
                    .sensoryFeedback(.selection, trigger: chosen?.date)
                ChartKey(unit: unit, norm: norm.map(text), hasGaps: segments.count > 1)
            }
        }
    }

    private var chosen: TrendPoint? {
        guard let touched else { return nil }
        return points.min { abs($0.date.timeIntervalSince(touched)) < abs($1.date.timeIntervalSince(touched)) }
    }

    private var readout: String {
        guard let chosen else { return localized(.Common.chartTouch) }
        let value = chosen.value.map(text) ?? localized(.Common.chartNoReading)
        return "\(chosen.date.formatted(dateFormat)): \(value)"
    }

    /// "58 ms", "62%".
    private func text(_ value: Double) -> String {
        switch scale {
        case .score: Wording.percent(Int(value.rounded()))
        // The chart of sleep is in hours.
        case .measure(.sleep): Measure.sleep.text(value * 60)
        case .measure(let measure): measure.text(value)
        case .plain(let unit): "\(Wording.axis(value.rounded()))\(unit.isEmpty ? "" : " \(unit)")"
        }
    }

    private func text(_ range: ClosedRange<Double>) -> String {
        switch scale {
        case .measure(.sleep): Measure.sleep.text(range.lowerBound * 60...range.upperBound * 60)
        case .measure(let measure): measure.text(range)
        default: "\(Int(range.lowerBound.rounded()))–\(text(range.upperBound))"
        }
    }

    private var isPercent: Bool {
        switch scale {
        case .score: true
        case .measure(let measure): measure.unit == "%"
        case .plain: false
        }
    }

    /// Nil when the numbers of the axis say it themselves.
    private var unit: String? {
        switch scale {
        case .score: nil
        case .measure(.sleep): localized(.Common.unitHours)
        case .measure(.steps): localized(.Common.unitSteps)
        case .measure(let measure): isPercent ? nil : measure.unit
        case .plain(let unit): unit.isEmpty ? nil : unit
        }
    }

    private var isScore: Bool {
        switch scale {
        case .score, .measure(.recovery): true
        default: false
        }
    }

    private var chart: some View {
        Chart {
            if let norm, let first = points.first?.date, let last = points.last?.date {
                RectangleMark(
                    xStart: .value(localized(.Common.chartMarkFrom), first),
                    xEnd: .value(localized(.Common.chartMarkTo), last),
                    yStart: .value(localized(.Common.chartMarkNormLow), norm.lowerBound),
                    yEnd: .value(localized(.Common.chartMarkNormHigh), norm.upperBound)
                )
                .foregroundStyle(DS.Palette.norm)
                NormEdges(range: norm)
            }
            if !compact, let chosen {
                RuleMark(x: .value(localized(.Common.chartMarkSelected), chosen.date))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .lineStyle(StrokeStyle(lineWidth: DS.Size.hairline))
            }
            ForEach(segments, id: \.first?.id) { segment in
                ForEach(segment) { point in
                    LineMark(
                        x: .value(localized(.Common.chartMarkDate), point.date), y: .value(title, point.value ?? .nan),
                        series: .value(localized(.Common.chartMarkSegment), segment.first?.date ?? point.date)
                    )
                    .foregroundStyle(tint.color)
                    .lineStyle(StrokeStyle(lineWidth: DS.Size.chartLine, lineCap: .round, lineJoin: .round))
                }
                // A single measurement between two gaps has no line, and the newest one is marked.
                if let point = segment.last, segment.count == 1 || point == lastMeasured {
                    PointMark(
                        x: .value(localized(.Common.chartMarkDate), point.date), y: .value(title, point.value ?? .nan)
                    )
                    .foregroundStyle(tint.color)
                }
            }
            // The value of the newest measurement, or of the touched one, written on the chart.
            if !compact, let point = chosen?.value == nil ? lastMeasured : chosen, let value = point.value {
                ValueLabel(date: point.date, value: value, text: text(value))
            }
        }
        .chartYScale(domain: domain)
        // Room for the newest point, so that it does not lie on the numbers of the axis.
        .chartXScale(range: .plotDimension(endPadding: DS.Size.tracePoint))
        .chartXAxis {
            if !compact {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(DS.Palette.line)
                    AxisValueLabel(format: dateFormat).foregroundStyle(DS.Palette.textSecondary)
                }
            }
        }
        .chartYAxis {
            if !compact {
                AxisMarks(values: isScore ? .stride(by: 25) : .automatic) { value in
                    AxisGridLine().foregroundStyle(DS.Palette.line)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(Wording.axis(number) + (isPercent ? "%" : ""))
                                .foregroundStyle(DS.Palette.textSecondary)
                        }
                    }
                }
            }
        }
        // The numbers are written next to the chart; larger labels would leave no room for it.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .environment(\.locale, Wording.locale)
        .frame(height: compact ? DS.Size.trace : DS.Size.chart)
        .accessibilityLabel(localized(.Common.chartLabel(title: title)))
        .accessibilityValue(spokenSummary)
    }

    /// Days, hours or seconds, whichever the points are apart.
    private var dateFormat: Date.FormatStyle {
        let time = Wording.timeStyle()
        guard let first = points.first?.date, let last = points.last?.date else { return time }
        let length = last.timeIntervalSince(first)
        if length > 2 * 86_400 { return Wording.dateStyle().day().month(.abbreviated) }
        return length > 300 ? time : time.second(.twoDigits)
    }

    private var spokenSummary: String {
        let latest = lastMeasured?.value.map { localized(.Common.chartLatest(value: text($0))) }
        return Wording.spoken(
            [latest, norm.map { localized(.Common.normRangeInline(range: text($0))) }].compactMap(\.self).joined(
                separator: ", "))
    }

    private var values: [Double] { points.compactMap(\.value) }
    private var lastMeasured: TrendPoint? { points.last { $0.value != nil } }

    /// Runs of consecutive measurements.
    var segments: [[TrendPoint]] {
        points.split { $0.value == nil }.map(Array.init)
    }

    private var domain: ClosedRange<Double> {
        if isScore { return 0...100 }
        let all = values + (norm.map { [$0.lowerBound, $0.upperBound] } ?? [])
        let low = all.min() ?? 0
        let high = all.max() ?? 1
        let margin = max((high - low) * 0.15, 0.5)
        return (low - margin)...(high + margin)
    }
}
