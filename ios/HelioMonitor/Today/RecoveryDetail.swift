import HelioAnalytics
import HelioLanguage
import SwiftUI

/// Where the recovery score comes from: every contributor, its value against the usual one and its influence.
struct RecoveryDetail: View {
    let day: TodayDay
    let freshness: String

    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                summary
                CardNote(Indicator.recoveryVersusReadiness)
                if let recovery = day.recovery {
                    CardGroup(title: localized(.Today.recoveryContributors), note: recovery.calculation) {
                        RowsCard {
                            ForEach(recovery.contributors, id: \.kind) { ContributorRow(contributor: $0) }
                        }
                    }
                    CardGroup(title: localized(.Today.recoveryBasis)) {
                        VStack(alignment: .leading, spacing: DS.Spacing.m) {
                            ForEach(recovery.basis, id: \.self) { Text($0).lead() }
                        }
                        .cardSurface()
                    }
                }
                CardNote(
                    localized(.Today.recoveryDisclaimer))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(Measure.recovery.title)
        .navigationSubtitle(freshness)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SymbolLabel(title: day.title, symbol: Measure.recovery.symbol, tint: Measure.recovery.tint)
            switch day.state {
            case .score(let score, let verdict, let reason):
                MeasureValue(
                    reading: .percent(score),
                    font: DS.Typography.valueLarge)
                heading(verdict)
                Text(reason).lead()
            case .learning(let nights, let needed):
                heading(localized(.Common.recoveryLearning))
                Text(RecoveryCard.progress(nights: nights, needed: needed)).lead()
            case .missing(let reason):
                if strap.isAwaitingData {
                    LoadingText()
                    Text(localized(.Common.recoveryAfterNight)).lead()
                } else {
                    heading(localized(.Common.recoveryNone))
                    Text(reason).lead()
                }
            }
        }
        .cardSurface()
        .accessibilityElement(children: .combine)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.headline)
            .foregroundStyle(DS.Palette.text)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ContributorRow: View {
    let contributor: Recovery.Contributor
    @Environment(StrapModel.self) private var strap: StrapModel?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth = DS.Size.symbol

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Spacing.l))
        layout {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                // Side by side, the largest sizes would break a long name inside a word.
                let heading =
                    typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.xs))
                    : AnyLayout(HStackLayout(spacing: DS.Spacing.s))
                heading {
                    Image(systemName: contributor.kind.measure.symbol)
                        .foregroundStyle(contributor.kind.measure.tint)
                        .frame(width: symbolWidth)
                    Text(contributor.kind.title).foregroundStyle(DS.Palette.text)
                }
                .font(DS.Typography.row)
                if let value = contributor.valueText {
                    Text(value)
                        .font(DS.Typography.headline)
                        .foregroundStyle(contributor.value == nil ? DS.Palette.textSecondary : DS.Palette.text)
                } else {
                    MissingValue()
                }
                if let usual = contributor.usualText { Text(usual).footnote() }
                Text(contributor.note).footnote()
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let impact = contributor.impact, let text = contributor.impactText {
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    Text(text).font(DS.Typography.value).foregroundStyle(DS.Palette.text)
                    ImpactBar(impact: impact, tint: contributor.kind.measure.tint)
                }
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : DS.Size.impactWidth, alignment: .leading)
            }
        }
        .padding(.vertical, DS.Spacing.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            contributor.valueText == nil && strap.isAwaitingData
                ? "\(contributor.kind.title), \(LoadingText.spoken)" : contributor.accessibilityText)
    }
}

/// Points taken from (left) or added to (right) a usual night. The number next to it is the exact value.
struct ImpactBar: View {
    let impact: Double
    let tint: ColorToken

    /// Points at which the bar reaches the edge.
    static let reach = 15.0

    /// Where the bar starts and how long it is, as parts of the whole width.
    static func span(_ impact: Double) -> (start: Double, length: Double) {
        let length = min(abs(impact) / reach, 1) / 2
        return (impact < 0 ? 0.5 - length : 0.5, length)
    }

    var body: some View {
        GeometryReader { proxy in
            let span = Self.span(impact)
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Palette.surfaceRaised)
                Capsule().fill(tint)
                    .frame(width: proxy.size.width * span.length)
                    .offset(x: proxy.size.width * span.start)
                Rectangle().fill(DS.Palette.textSecondary)
                    .frame(width: DS.Size.hairline)
                    .offset(x: proxy.size.width / 2)
            }
        }
        .frame(height: DS.Size.impactBar)
        .accessibilityHidden(true)
    }
}
