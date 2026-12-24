import HelioLanguage
import SwiftUI

/// One measure of one day: value, norm and the 30 days up to it.
struct MeasureDetail: View {
    let measure: Measure
    let day: TodayDay
    let freshness: String
    @Environment(StrapModel.self) private var strap: StrapModel?

    private var reading: MeasureReading? { day.readings[measure] }
    private var chart: TodayDay.Chart? { day.charts[measure] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    SymbolLabel(title: day.title, symbol: measure.symbol, tint: measure.tint)
                    MeasureValue(reading: reading, font: DS.Typography.valueLarge)
                    if let footnote = reading?.footnote { line(Wording.capitalized(footnote)) }
                    if let norm = day.norms[measure] { line(Wording.capitalized(norm)) }
                }
                .cardSurface()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
                TrendChart(measure: measure, points: chart?.points ?? [], norm: chart?.norm, isCard: true)
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    Text(measure.explanation).lead()
                    if chart?.norm != nil {
                        Text(
                            localized(.Today.measureBand)
                        )
                        .footnote()
                    }
                }
                .padding(.horizontal, DS.Spacing.l)
                .padding(.top, DS.Spacing.s)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(measure.title)
        .navigationSubtitle(freshness)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.label)
            .foregroundStyle(DS.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var accessibilityText: String {
        [
            day.title, measure.accessibilityText(for: reading, missing: strap.missing(localized(.Common.noDataInline))),
            day.norms[measure],
        ]
        .compactMap(\.self).joined(separator: ", ")
    }
}

extension Measure {
    /// What the number is, in one or two sentences.
    var explanation: String {
        switch self {
        case .recovery: localized(.Today.measureRecovery)
        case .sleep: localized(.Today.measureSleep)
        case .hrv: localized(.Today.measureHrv)
        case .restingHeartRate: localized(.Today.measureRestingHeartRate)
        case .liveHeartRate: localized(.Today.measureLiveHeartRate)
        case .stress: localized(.Today.measureStress)
        case .spo2: localized(.Today.measureSpo2)
        case .skinTemperature:
            localized(.Today.measureSkinTemperature)
        case .respiration: localized(.Today.measureRespiration)
        case .steps: localized(.Today.measureSteps)
        }
    }
}
