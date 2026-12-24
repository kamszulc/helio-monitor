import HelioAnalytics
import HelioLanguage
import HelioProtocol
import SwiftUI

/// One measure through one night.
struct NightMeasureScreen: View {
    let measure: Measure
    let day: CalendarDay
    let today: CalendarDay
    let vitals: NightVitals
    @Environment(\.appData) private var data
    @State private var trace: NightTrace?
    @State private var hasFailed = false

    var body: some View {
        ScrollView {
            NightMeasureView(measure: measure, vitals: vitals, trace: trace, hasFailed: hasFailed)
                .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(measure.title)
        .navigationSubtitle(SleepText.night(day, today: today))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: vitals.night) { await load() }
    }

    private func load() async {
        guard let data else { return }
        do {
            trace = try await NightTrace.load(measure, of: vitals.night, from: data.database)
            hasFailed = false
        } catch {
            if !Task.isCancelled { hasFailed = trace == nil }
        }
    }
}

/// The content of `NightMeasureScreen`, apart from loading.
struct NightMeasureView: View {
    let measure: Measure
    let vitals: NightVitals
    /// Nil until it is loaded.
    let trace: NightTrace?
    var hasFailed = false
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        let reading = vitals.reading(measure)
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                MeasureLabel(measure: measure)
                ViewThatFits(in: .horizontal) {
                    MeasureValue(reading: reading, font: DS.Typography.valueLarge).lineLimit(1).fixedSize()
                    MeasureValue(reading: reading)
                }
                if let footnote = reading?.footnote { Text(Wording.capitalized(footnote)).footnote() }
            }
            .cardSurface()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                measure.accessibilityText(for: reading, missing: strap.missing(localized(.Common.noDataInline))))

            chart
            RowsCard {
                ForEach(facts, id: \.title) { fact in
                    ValueRow(fact.title, value: fact.value).padding(.vertical, DS.Spacing.m)
                }
            }
            CardNote(measure.nightMeaning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var chart: some View {
        if let trace {
            if trace.lowest == nil {
                SyncAwareEmptyState(
                    title: localized(.Sleep.measureEmptyTitle), message: localized(.Sleep.measureEmptyMessage),
                    symbol: measure.symbol)
            } else {
                TrendChart(measure: measure, points: trace.points, isCard: true)
            }
        } else if hasFailed {
            EmptyState(
                title: localized(.Sleep.measureFailedTitle), message: localized(.Sleep.measureFailedMessage),
                symbol: "exclamationmark.triangle")
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: DS.Size.chart).cardSurface()
        }
    }

    private var facts: [(title: String, value: String)] {
        let night = vitals.night
        let isHeartRate = measure == .restingHeartRate
        let facts: [(String, String?)] = [
            (localized(.Sleep.factUsual), vitals.rangeText(measure) ?? strap.missing()),
            (localized(.Sleep.factSleepHeartRate), isHeartRate ? night.sleepHeartRate.map { measure.text($0) } : nil),
            (
                localized(.Sleep.factLowestTime),
                isHeartRate ? night.lowestHeartRateTime.map { SleepText.time($0) } : nil
            ),
            (localized(.Sleep.factLowest), trace?.lowest.map { measure.text($0) }),
            (localized(.Sleep.factHighest), trace?.highest.map { measure.text($0) }),
        ]
        return facts.compactMap { title, value in value.map { (title, $0) } }
    }
}

extension Measure {
    /// How the number of the night comes from the measurements on the chart.
    fileprivate var nightMeaning: String {
        switch self {
        case .restingHeartRate: localized(.Sleep.meaningRestingHeartRate)
        case .hrv: localized(.Sleep.meaningHrv)
        case .spo2: localized(.Sleep.meaningSpo2)
        case .respiration: localized(.Sleep.meaningRespiration)
        case .skinTemperature: localized(.Sleep.meaningSkinTemperature)
        default: ""
        }
    }
}
