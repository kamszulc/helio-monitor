import HelioAnalytics
import HelioLanguage
import SwiftUI

/// What to do today: the score and one sentence.
struct ReadinessCard: View {
    let day: TodayDay
    private var readiness: TrainingReadiness? { day.indicators.readiness }
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                SymbolLabel(
                    title: Indicator.readiness.title, symbol: Indicator.readiness.symbol,
                    tint: Indicator.readiness.tint)
                Spacer(minLength: DS.Spacing.s)
                Chevron()
            }
            MeasureValue(reading: readiness?.score.map(Indicator.score), font: DS.Typography.valueLarge)
            if let message {
                Text(message)
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let value = readiness?.score.map(Wording.percent) ?? strap.missing(localized(.Today.noScoreInline))
        return Wording.spoken(
            [Indicator.readiness.title, value, message].compactMap(\.self).joined(separator: ", "))
    }

    /// Nothing while the data that would change it is on the way.
    private var message: String? {
        strap.isAwaitingData && readiness?.score == nil ? nil : day.readinessMessage
    }
}

/// How much is left, with the course of the day next to it.
struct EnergyCard: View {
    let day: TodayDay
    @Environment(StrapModel.self) private var strap: StrapModel?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var energy: Energy? { day.indicators.energy }

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: DS.Spacing.l))
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                SymbolLabel(
                    title: Indicator.energy.title, symbol: Indicator.energy.symbol, tint: Indicator.energy.tint)
                Spacer(minLength: DS.Spacing.s)
                Chevron()
            }
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    MeasureValue(reading: energy?.latest.map(Indicator.score), font: DS.Typography.valueLarge)
                    if let note { Text(note).footnote().fixedSize(horizontal: false, vertical: true) }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if let course = energy?.coursePoints, course.contains(where: { $0.value != nil }) {
                    TrendChart(
                        title: Indicator.energy.title, tint: Indicator.energy.tint, symbol: Indicator.energy.symbol,
                        points: course, compact: true, scale: .score
                    )
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : DS.Size.traceWidth)
                    .accessibilityHidden(true)
                }
            }
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Wording.spoken(
                [
                    Indicator.energy.title,
                    energy?.latest.map(Wording.percent) ?? strap.missing(localized(.Today.noScoreInline)),
                    note,
                ].compactMap(\.self).joined(separator: ", ")))
    }

    private var note: String? {
        guard let energy else { return nil }
        if let withheld = energy.withheld { return strap.isAwaitingData ? nil : withheld.text }
        let wake = energy.atWake.map { localized(.Today.scoreAfterWake(value: Wording.percent($0))) }
        return [wake, energy.isEstimated ? localized(.Today.estimateInline) : nil].compactMap(\.self).joined(
            separator: ", ")
    }
}

extension Energy {
    var coursePoints: [TrendPoint] {
        guard let course else { return [] }
        return course.values.enumerated().map { index, value in
            TrendPoint(
                date: Date(timeIntervalSince1970: TimeInterval(course.start + index * Course.stepSeconds)),
                value: value)
        }
    }
}

/// A row of a card for a score: name and a line under it on the left, the value on the right.
struct IndicatorRow<Extra: View>: View {
    let indicator: Indicator
    let reading: MeasureReading?
    let note: String?
    /// False for a row whose words are the value.
    var hasValue = true
    var spoken: String?
    @ViewBuilder var extra: Extra
    @Environment(StrapModel.self) private var strap: StrapModel?
    @ScaledMetric(relativeTo: .callout) private var symbolWidth = DS.Size.symbol
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    HStack {
                        symbol
                        Spacer()
                        Chevron()
                    }
                    words
                    if hasValue { MeasureValue(reading: reading) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                symbol
                // Exactly the room left: a wrapped text can round itself up to a little more.
                words.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if hasValue { MeasureValue(reading: reading).fixedSize() }
                Chevron()
            }
        }
        .padding(.vertical, DS.Spacing.m)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                indicator.title,
                spoken ?? reading?.spoken ?? (hasValue ? strap.missing(localized(.Today.noScoreInline)) : nil),
                shownNote,
            ]
            .compactMap(\.self).joined(separator: ", ")
            .replacing("–", with: " \(localized(.Common.spokenRangeWord)) "))
    }

    private var shownNote: String? {
        note ?? (!hasValue && strap.isAwaitingData ? LoadingText.spoken : nil)
    }

    private var symbol: some View {
        Image(systemName: indicator.symbol)
            .font(DS.Typography.headline)
            .foregroundStyle(indicator.tint)
            .frame(width: symbolWidth)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(indicator.title).font(DS.Typography.row).foregroundStyle(DS.Palette.text)
            if let shownNote { Text(shownNote).footnote() }
            extra
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SleepScoreRow: View {
    let score: SleepScore?
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        IndicatorRow(indicator: .sleepScore, reading: score?.value.map(Indicator.score), note: note) { EmptyView() }
    }

    private var note: String? {
        if let source = score?.source {
            return source == .strap ? localized(.Today.scoreFromStrap) : localized(.Today.scoreFromApp)
        }
        return strap.isAwaitingData ? nil : score?.withheld?.text
    }
}

struct LoadFocusRow: View {
    let focus: LoadFocus?
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        IndicatorRow(
            indicator: .loadFocus, reading: nil,
            note: strap.isAwaitingData && focus?.withheld != nil
                ? nil : focus?.summary ?? strap.missing(localized(.Common.noData)), hasValue: false
        ) {
            if let focus, focus.withheld == nil { LoadShareBar(focus: focus) }
        }
    }
}

struct VO2MaxRow: View {
    let result: VO2Max?
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        IndicatorRow(
            indicator: .vo2Max, reading: result?.value.map(Indicator.fitness),
            note: result?.sourceText ?? (strap.isAwaitingData ? nil : result?.withheld?.text)
        ) { EmptyView() }
    }
}

/// The three kinds of load as parts of one bar. The words next to it say the same.
struct LoadShareBar: View {
    let focus: LoadFocus

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: DS.Size.hairline * 2) {
                ForEach(LoadParts.Kind.allCases, id: \.self) { kind in
                    Capsule().fill(kind.tint)
                        .frame(width: max(0, (proxy.size.width - 4) * (focus.share(of: kind) ?? 0)))
                }
            }
        }
        .frame(height: DS.Size.impactBar)
        .accessibilityHidden(true)
    }
}
