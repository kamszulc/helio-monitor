import Charts
import HelioLanguage
import SwiftUI

extension View {
    /// Reads the chart under a finger: at a short tap, and while it is held and moved.
    func chartReading<X: Plottable & Equatable>(_ read: @escaping (X) -> Void) -> some View {
        modifier(ChartReading(read: read))
    }
}

/// What a tap needs to find its value. Not observed: it changes while the chart is drawn.
@MainActor private final class ChartPlot {
    private(set) var proxy: ChartProxy?
    private(set) var frame = CGRect.zero

    func update(_ proxy: ChartProxy, frame: CGRect) {
        self.proxy = proxy
        self.frame = frame
    }
}

/// `chartXSelection` answers only to a finger that stays for a moment, so the tap is added next to it. An overlay or
/// `chartGesture` would take the hold or the scrolling of the page away.
private struct ChartReading<X: Plottable & Equatable>: ViewModifier {
    let read: (X) -> Void

    @State private var plot = ChartPlot()
    @State private var held: X?

    func body(content: Content) -> some View {
        content
            .chartXSelection(value: $held)
            .chartBackground { proxy in
                GeometryReader { geometry in
                    let _ = plot.update(proxy, frame: proxy.plotFrame.map { geometry[$0] } ?? .zero)
                    Color.clear
                }
            }
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    let x = min(max(tap.location.x - plot.frame.minX, 0), max(0, plot.frame.width - 1))
                    if let value: X = plot.proxy?.value(atX: x) { read(value) }
                }
            )
            // Nil when the finger is lifted.
            .onChange(of: held) { _, held in
                if let held { read(held) }
            }
    }
}

/// What is written under a chart: the norm band with its range, the unit of the axis and what a break means.
struct ChartKey: View {
    /// Nil when the numbers of the axis say it themselves.
    let unit: String?
    /// The range in words, "41–55 ms".
    let norm: String?
    let hasGaps: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            if let norm {
                HStack(spacing: DS.Spacing.s) {
                    RoundedRectangle(cornerRadius: DS.Radius.mark)
                        .fill(DS.Palette.norm)
                        .strokeBorder(DS.Palette.textSecondary, lineWidth: DS.Size.hairline)
                        .frame(width: DS.Size.dot, height: DS.Size.dot)
                        .accessibilityHidden(true)
                    Text(localized(.Common.normRange(range: norm))).footnote()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Wording.spoken(localized(.Common.normRange(range: norm))))
            }
            let words = [
                unit.map { localized(.Common.chartAxis(unit: $0)) }, hasGaps ? localized(.Common.chartGap) : nil,
            ].compactMap(\.self)
            if !words.isEmpty { Text(words.joined(separator: " ")).footnote() }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Dashed edges of the norm band, which on its own is faint on a card.
struct NormEdges: ChartContent {
    let range: ClosedRange<Double>

    var body: some ChartContent {
        ForEach([range.lowerBound, range.upperBound], id: \.self) { value in
            RuleMark(y: .value(localized(.Common.chartMarkNorm), value))
                .foregroundStyle(DS.Palette.textSecondary.color.opacity(DS.Opacity.context))
                .lineStyle(StrokeStyle(lineWidth: DS.Size.hairline, dash: [DS.Spacing.xs]))
                .accessibilityHidden(true)
        }
    }
}

/// The value of one point, written on the chart next to it.
struct ValueLabel: ChartContent {
    let date: Date
    let value: Double
    let text: String

    var body: some ChartContent {
        PointMark(
            x: .value(localized(.Common.chartMarkDate), date), y: .value(localized(.Common.chartMarkValue), value)
        )
        .symbolSize(0)
        .annotation(
            position: .top, spacing: DS.Spacing.xs,
            overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .chart))
        ) {
            Text(text)
                .font(DS.Typography.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(DS.Palette.text)
                .padding(.horizontal, DS.Spacing.xs)
                .background(DS.Palette.surface.color, in: .rect(cornerRadius: DS.Radius.mark))
        }
        .accessibilityHidden(true)
    }
}
