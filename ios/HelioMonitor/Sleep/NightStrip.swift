import HelioAnalytics
import HelioLanguage
import HelioProtocol
import SwiftUI

/// Nights as bars of their length, seven at a time with their average. Scrolls to earlier ones; a tap opens the night.
struct NightStrip: View {
    let days: [CalendarDay]
    let selected: CalendarDay
    /// Nil for a night without data.
    let minutesAsleep: (CalendarDay) -> Int?
    let select: (CalendarDay) -> Void
    /// The newest night in sight.
    @State private var last: CalendarDay?

    private static let shown = 7

    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        let lengths = Dictionary(uniqueKeysWithValues: days.map { ($0, minutesAsleep($0)) })
        let longest = max(lengths.values.compactMap(\.self).max() ?? 1, 1)
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            heading
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(days, id: \.self) { day in
                        Button {
                            select(day)
                        } label: {
                            NightBar(
                                day: day, share: lengths[day]?.map { Double($0) / Double(longest) },
                                length: lengths[day]?.map(SleepText.clock),
                                isSelected: day == selected)
                        }
                        .buttonStyle(PressableStyle())
                        .containerRelativeFrame(.horizontal, count: Self.shown, spacing: 0)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .defaultScrollAnchor(.trailing, for: .initialOffset)
            .defaultScrollAnchor(.leading, for: .alignment)
            .scrollPosition(id: $last, anchor: .trailing)
            .fixedSize(horizontal: false, vertical: true)
            // The date of the chosen night stands above in the user's text size.
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .cardSurface()
        .onChange(of: selected) {
            guard !shown.contains(selected), let index = days.firstIndex(of: selected) else { return }
            last = days[max(index, min(Self.shown, days.count) - 1)]
        }
        // One stop for VoiceOver instead of hundreds.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localized(.Sleep.stripChoice))
        .accessibilityValue(spoken(lengths[selected] ?? nil))
        .accessibilityAdjustableAction { direction in
            guard let index = days.firstIndex(of: selected) else { return }
            switch direction {
            case .increment: if index + 1 < days.count { select(days[index + 1]) }
            case .decrement: if index > 0 { select(days[index - 1]) }
            @unknown default: break
            }
        }
    }

    private var heading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.m) {
                title
                Spacer(minLength: 0)
                average
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 0) {
                title
                average
            }
        }
        .contentTransition(.numericText())
    }

    private var title: some View {
        Text(titleText).font(DS.Typography.cardTitle).foregroundStyle(DS.Palette.text)
    }

    @ViewBuilder private var average: some View {
        let known = shown.compactMap(minutesAsleep)
        if !known.isEmpty {
            Text(localized(.Sleep.stripAverage(length: SleepText.shortDuration(known.reduce(0, +) / known.count))))
                .font(DS.Typography.label)
                .foregroundStyle(DS.Palette.textSecondary)
        }
    }

    private var titleText: String {
        guard let first = shown.first, let last = shown.last, last != days.last else {
            return localized(.Sleep.stripLast(count: Self.shown))
        }
        let clock = DayClock()
        let period = Wording.days(
            clock.noon(of: DayNumber(first)), clock.noon(of: DayNumber(last)), today: days.last.map(DayNumber.init))
        return localized(.Sleep.stripPeriod(period: period))
    }

    private var shown: ArraySlice<CalendarDay> {
        let end = last.flatMap(days.firstIndex) ?? days.count - 1
        return days[max(0, end - Self.shown + 1)...end]
    }

    private func spoken(_ minutes: Int?) -> String {
        "\(SleepText.night(selected, today: days.last ?? selected)), \(minutes.map { SleepText.duration($0).spoken } ?? strap.missing(localized(.Common.noDataInline)))"
    }
}

private struct NightBar: View {
    let day: CalendarDay
    /// Of the longest night; nil without data.
    let share: Double?
    /// "7:12" above the bar.
    let length: String?
    let isSelected: Bool

    var body: some View {
        VStack(spacing: DS.Spacing.xs) {
            Text(verbatim: length ?? " ").monospacedDigit()
            Group {
                if let share {
                    RoundedRectangle(cornerRadius: DS.Radius.mark)
                        .fill(DS.Palette.sleep.opacity(isSelected ? 1 : DS.Opacity.context))
                        .frame(width: DS.Size.nightBarWidth, height: max(DS.Size.nightBar * share, DS.Size.chartLine))
                        .modifier(Growing())
                } else {
                    Text(localized(.Sleep.stripNone))
                }
            }
            .frame(height: DS.Size.nightBar, alignment: .bottom)
            Text(SleepText.weekday(day)).fontWeight(isSelected ? .semibold : nil)
            Text(verbatim: "\(day.day)").monospacedDigit().fontWeight(isSelected ? .semibold : nil)
        }
        .font(DS.Typography.caption)
        .foregroundStyle(isSelected ? DS.Palette.text : DS.Palette.textSecondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }
}
