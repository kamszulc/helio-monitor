import HelioLanguage
import SwiftUI

/// What the recovery card shows. Thresholds and wording come from the caller.
enum RecoveryState: Equatable {
    case score(Int, verdict: String, reason: String)
    /// Not enough valid nights for a score yet.
    case learning(nights: Int, needed: Int)
    /// The norm is known, but last night has no usable data.
    case missing(reason: String)

    var score: Int? {
        if case .score(let value, _, _) = self { value } else { nil }
    }
}

/// Today's recovery: the score, what it means and why, with the scores of the last days as bars.
struct RecoveryCard: View {
    let state: RecoveryState
    /// Scores of the days before, oldest first; nil is a day without a score.
    let history: [Int?]

    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = DS.Size.heroNumber
    @Environment(StrapModel.self) private var strap: StrapModel?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            MeasureLabel(measure: .recovery)
            switch state {
            case .score(let score, let verdict, let reason):
                withBars {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(score, format: .number)
                            .font(DS.Typography.display(heroSize, limit: DS.Size.heroNumberMax))
                            .foregroundStyle(DS.Palette.text)
                            .contentTransition(.numericText())
                        Text(verbatim: "%")
                            .font(DS.Typography.valueLarge)
                            .foregroundStyle(DS.Palette.textSecondary)
                    }
                    .lineLimit(1)
                    .fixedSize()
                    headline(verdict)
                }
                line(reason)
            case .learning(let nights, let needed):
                headline(localized(.Common.recoveryLearning))
                HStack(spacing: DS.Spacing.s) {
                    ForEach(0..<needed, id: \.self) { index in
                        Circle()
                            .fill(index < nights ? DS.Palette.recovery : DS.Palette.surfaceRaised)
                            .frame(width: DS.Size.dot)
                    }
                }
                .padding(.vertical, DS.Spacing.xs)
                line(Self.progress(nights: nights, needed: needed))
            case .missing(let reason):
                withBars {
                    if strap.isAwaitingData {
                        LoadingText()
                        line(localized(.Common.recoveryAfterNight))
                    } else {
                        headline(localized(.Common.recoveryNone))
                        line(reason)
                    }
                }
            }
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// Words on the left, the last days on the right.
    private func withBars(@ViewBuilder _ words: () -> some View) -> some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: DS.Spacing.l))
        return layout {
            VStack(alignment: .leading, spacing: 0) { words() }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if (history + [state.score]).contains(where: { $0 != nil }) {
                VStack(alignment: .trailing, spacing: DS.Spacing.xs) {
                    bars
                    Text(localized(.Common.recoveryDays(count: history.count + 1))).footnote()
                }
            }
        }
    }

    /// A day without a score leaves its place empty.
    private var bars: some View {
        HStack(alignment: .bottom, spacing: DS.Size.scoreBarGap) {
            ForEach(Array((history + [state.score]).enumerated()), id: \.offset) { index, score in
                RoundedRectangle(cornerRadius: DS.Radius.mark)
                    .fill(DS.Palette.recovery.opacity(index == history.count ? 1 : DS.Opacity.context))
                    .frame(width: DS.Size.scoreBarWidth, height: DS.Size.scoreBars * CGFloat(score ?? 0) / 100)
                    // The track is 100%. A day without a score has none, so the gap stays.
                    .frame(height: DS.Size.scoreBars, alignment: .bottom)
                    .background(
                        score == nil ? .clear : DS.Palette.surfaceRaised.color,
                        in: .rect(cornerRadius: DS.Radius.mark))
            }
        }
        .frame(height: DS.Size.scoreBars, alignment: .bottom)
        .modifier(Growing())
    }

    private func headline(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.headline)
            .foregroundStyle(DS.Palette.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.label)
            .foregroundStyle(DS.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            // Exactly the width that is left: a wrapped text can round itself up to a little more.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    /// The night that completes the norm is not scored itself: it cannot be compared with a norm it is part of.
    static func progress(nights: Int, needed: Int) -> String {
        localized(
            nights < needed
                ? .Common.recoveryProgress(nights: nights, needed: needed)
                : .Common.recoveryProgressLast(nights: nights, needed: needed))
    }

    var accessibilityText: String {
        switch state {
        case .score(let score, let verdict, let reason):
            Wording.spoken(
                localized(
                    .Common.recoverySpokenScore(score: Wording.percent(score), verdict: verdict, reason: reason)))
        case .learning(let nights, let needed):
            localized(.Common.recoverySpokenLearning(progress: Self.progress(nights: nights, needed: needed)))
        case .missing(let reason):
            localized(
                strap.isAwaitingData
                    ? .Common.recoverySpokenLoading : .Common.recoverySpokenMissing(reason: reason))
        }
    }
}
