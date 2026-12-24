import HelioAnalytics
import HelioLanguage
import SwiftUI

/// The raw measurements of one day, one row each.
struct DayMeasurementsScreen: View {
    let series: TrendSeries
    let today: DayNumber
    @State var day: DayNumber
    @State private var loaded: (day: DayNumber, measurements: DayMeasurements?)?
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data

    private struct Request: Equatable {
        let day: DayNumber
        let version: Int
    }

    var body: some View {
        List {
            Group {
                header
                // Nothing of another day may stay under the new date.
                if let loaded, loaded.day == day {
                    if let measurements = loaded.measurements {
                        if measurements.sections.isEmpty {
                            Section {
                                if strap.isAwaitingData {
                                    LoadingText()
                                } else {
                                    Text(localized(.Trends.dayNothing)).lead()
                                }
                            }
                        }
                        ForEach(measurements.sections, content: section)
                    } else {
                        Section {
                            Text(localized(.Trends.dayFailed)).lead()
                        }
                    }
                } else {
                    Section { ProgressView(localized(.Trends.dayLoading)).frame(maxWidth: .infinity) }
                }
            }
            .groupedRow()
        }
        .groupedStyle()
        .navigationTitle(series.kind.measurementsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Request(day: day, version: strap.dataVersion)) { await load() }
    }

    private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                let title = Wording.capitalized(
                    Wording.day(value?.date ?? DayClock().noon(of: day), today: today))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Spacing.s) {
                        heading(title).lineLimit(1)
                        Spacer(minLength: 0)
                        steps
                    }
                    VStack(alignment: .leading, spacing: DS.Spacing.s) {
                        heading(title)
                        steps
                    }
                }
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    TrendLabel(kind: series.kind)
                    MeasureValue(reading: value?.value.map { series.kind.reading($0, norm: series.norm) })
                    if let note = value?.note { Text(note).footnote() }
                }
                .accessibilityElement(children: .combine)
            }
            .padding(.vertical, DS.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(DS.Typography.headline)
            .foregroundStyle(DS.Palette.text)
            .accessibilityAddTraits(.isHeader)
    }

    private var steps: some View {
        HStack(spacing: DS.Spacing.s) {
            StepButton.previous(localized(.Trends.previousDay)) { day = day - 1 }
                .disabled(day <= series.days.first?.day ?? day)
            StepButton.next(localized(.Trends.nextDay)) { day = day + 1 }
                .disabled(day >= series.days.last?.day ?? day)
        }
    }

    private var value: TrendDay? { series.day(day) }

    private func section(_ section: DayMeasurements.Section) -> some View {
        Section {
            ForEach(section.rows) { ValueRow($0.title, value: $0.value ?? Optional(strap).missing()) }
        } header: {
            Text(section.title)
        } footer: {
            if let note = section.note { Text(note).footnote() }
        }
    }

    private func load() async {
        guard let data else { return }
        let day = day
        let measurements = try? await DayMeasurements.load(series.kind, on: day, from: data.database)
        if !Task.isCancelled { loaded = (day, measurements) }
    }
}
