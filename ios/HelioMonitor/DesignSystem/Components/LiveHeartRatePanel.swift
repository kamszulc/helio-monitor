import HelioLanguage
import SwiftUI

/// Current heart rate with the last minutes next to it.
struct LiveHeartRatePanel: View {
    let beatsPerMinute: Int?
    let trace: [TrendPoint]
    /// Under the value: range of the trace, or why there is no signal.
    let note: String
    /// The first number is still to come.
    var isWaiting = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: DS.Spacing.l) {
                    VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                        MeasureLabel(measure: .liveHeartRate)
                        value
                    }
                    .fixedSize()
                    Spacer(minLength: 0)
                    chart.frame(width: DS.Size.traceWidth)
                }
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    MeasureLabel(measure: .liveHeartRate)
                    value
                    chart
                }
            }
            Text(note)
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Measure.liveHeartRate.accessibilityText(
                for: reading, missing: localized(isWaiting ? .Common.waitingReadingInline : .Common.noDataInline))
        )
        .accessibilityHint(localized(.Common.liveHeartRateHint))
    }

    @ViewBuilder private var value: some View {
        if reading == nil, isWaiting {
            LoadingText(title: localized(.Common.waiting), spoken: localized(.Common.waitingReading))
        } else if let reading {
            MeasureValue(reading: reading, font: DS.Typography.valueLarge)
        } else {
            Text(localized(.Common.noData))
                .font(DS.Typography.headline)
                .foregroundStyle(DS.Palette.textSecondary)
        }
    }

    @ViewBuilder private var chart: some View {
        if beatsPerMinute != nil, !trace.isEmpty {
            TrendChart(measure: .liveHeartRate, points: trace, compact: true)
        }
    }

    private var reading: MeasureReading? {
        beatsPerMinute.map { Measure.liveHeartRate.reading(Double($0), note: note) }
    }
}
