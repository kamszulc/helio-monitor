import HelioAnalytics
import HelioLanguage
import SwiftUI

/// One score of one day: value, chart, what it is made of and how it is worked out.
struct IndicatorDetail: View {
    let indicator: Indicator
    let day: TodayDay
    let freshness: String
    @Environment(StrapModel.self) private var strap: StrapModel?

    private var results: TodayIndicators { day.indicators }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                summary
                if indicator == .readiness { CardNote(Indicator.recoveryVersusReadiness) }
                chart
                let parts = results.parts(indicator)
                if !parts.isEmpty {
                    CardGroup(title: day.isToday ? localized(.Today.detailPartsToday) : localized(.Today.detailParts)) {
                        RowsCard {
                            ForEach(parts) { PartRow(part: $0) }
                        }
                    }
                }
                CardGroup(title: localized(.Today.detailMethod)) {
                    VStack(alignment: .leading, spacing: DS.Spacing.m) {
                        ForEach(indicator.method, id: \.self) { Text($0).lead() }
                    }
                    .cardSurface()
                }
                CardNote(indicator.note)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(indicator.title)
        .navigationSubtitle(freshness)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SymbolLabel(title: day.title, symbol: indicator.symbol, tint: indicator.tint)
            if indicator == .loadFocus {
                if strap.isAwaitingData && results.loadFocus?.withheld != nil {
                    LoadingText()
                } else if let focus = results.loadFocus {
                    Text(focus.summary)
                        .font(DS.Typography.headline)
                        .foregroundStyle(DS.Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    MissingValue()
                }
            } else {
                MeasureValue(reading: reading, font: DS.Typography.valueLarge)
            }
            if let note { Text(note).lead() }
            Text(indicator.explanation).footnote().fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
        .accessibilityElement(children: .combine)
    }

    private var reading: MeasureReading? {
        switch indicator {
        case .sleepScore: results.sleepScore?.value.map(Indicator.score)
        case .readiness: results.readiness?.score.map(Indicator.score)
        case .energy: results.energy?.latest.map(Indicator.score)
        case .vo2Max: results.vo2Max?.value.map(Indicator.fitness)
        case .loadFocus: nil
        }
    }

    /// The source or the advice, or how much is still needed.
    private var note: String? {
        if reading == nil && strap.isAwaitingData { return nil }
        return switch indicator {
        case .sleepScore:
            results.sleepScore?.source.map {
                $0 == .strap ? localized(.Today.scoreFromStrap) : localized(.Today.scoreFromApp)
            }
                ?? results.sleepScore?.withheld?.text
        case .readiness: day.readinessMessage
        case .energy:
            results.energy?.withheld?.text
                ?? results.energy?.atWake.map { localized(.Today.scoreAfterWake(value: Wording.percent($0))) }
        case .vo2Max: results.vo2Max?.sourceText ?? results.vo2Max?.withheld?.text
        case .loadFocus: nil
        }
    }

    @ViewBuilder private var chart: some View {
        switch indicator {
        case .loadFocus:
            if let focus = results.loadFocus, focus.withheld == nil {
                VStack(alignment: .leading, spacing: DS.Spacing.m) {
                    LoadShareBar(focus: focus)
                    ForEach(LoadParts.Kind.allCases, id: \.self) { kind in
                        SwatchRow(
                            tint: kind.tint, title: kind.title,
                            detail: localized(.Today.detailAtLeast(percent: Int(kind.minimumShare * 100))),
                            value: focus.percent(kind) ?? "", isDense: true)
                    }
                }
                .cardSurface()
            }
        case .energy:
            if let course = results.energy?.coursePoints, course.contains(where: { $0.value != nil }) {
                line(course, caption: localized(.Today.detailCourse))
            }
            line(results.histories[.energy] ?? [], caption: localized(.Today.detailHistoryAfterWake))
        case .sleepScore, .readiness, .vo2Max:
            line(results.histories[indicator] ?? [], caption: localized(.Today.detailHistory))
        }
    }

    private func line(_ points: [TrendPoint], caption: String) -> some View {
        CardGroup(title: caption) {
            TrendChart(
                title: indicator.title, tint: indicator.tint, symbol: indicator.symbol, points: points, isCard: true,
                scale: indicator == .vo2Max ? .plain(unit: "ml/kg/min") : .score)
        }
    }
}

private struct PartRow: View {
    let part: TodayIndicators.Part

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.m) {
                name
                Spacer(minLength: DS.Spacing.m)
                value
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 0) {
                name
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(DS.Typography.rowText)
        .monospacedDigit()
        .padding(.vertical, DS.Spacing.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Wording.spoken(
                "\(part.title), \(part.value ?? localized(.Common.noDataInline))".replacing("−", with: "minus ")))
    }

    private var name: some View { Text(part.title).foregroundStyle(DS.Palette.text) }

    private var value: some View {
        Text(part.value ?? localized(.Common.noDataInline))
            .fontWeight(.semibold)
            .foregroundStyle(part.value == nil ? DS.Palette.textSecondary : DS.Palette.text)
    }
}
