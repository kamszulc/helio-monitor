import HelioAnalytics
import HelioLanguage
import SwiftUI

/// The months and years there is anything to look at, from the first day with data to today.
struct PeriodChoice: Equatable {
    let earliest: DayNumber
    let today: DayNumber

    /// Newest first.
    var years: [Int] { earliest <= today ? (earliest.year...today.year).reversed() : [today.year] }

    /// Otherwise there is only the current month.
    var isWorthwhile: Bool { earliest < CalendarPeriod(.month, containing: today).days.lowerBound }

    /// A month before the first day or after today is not offered. An empty one in between is.
    func contains(month: Int, of year: Int) -> Bool {
        let days = Self.period(month: month, of: year, today: today).days
        return days.upperBound >= earliest && days.lowerBound <= today
    }

    /// The period keeps `today` as its day when it has it, else its last day, as with the arrows.
    static func period(month: Int, of year: Int, today: DayNumber) -> CalendarPeriod {
        anchored(CalendarPeriod(.month, containing: DayNumber(year: year, month: month, day: 1)), today)
    }

    static func period(year: Int, today: DayNumber) -> CalendarPeriod {
        anchored(CalendarPeriod(.year, containing: DayNumber(year: year, month: 1, day: 1)), today)
    }

    private static func anchored(_ period: CalendarPeriod, _ today: DayNumber) -> CalendarPeriod {
        let days = period.days
        return CalendarPeriod(period.unit, containing: days.contains(today) ? today : days.upperBound)
    }
}

/// Every year with its months: one tap shows a month or a whole year, however long ago.
struct PeriodChooser: View {
    @Binding var period: CalendarPeriod
    let choice: PeriodChoice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    PeriodChooserList(period: period, choice: choice) { chosen in
                        period = chosen
                        dismiss()
                    }
                    .padding(.horizontal, DS.Spacing.screen)
                }
                .onAppear { reader.scrollTo(period.anchor.year, anchor: .top) }
            }
            .background(DS.Palette.background)
            .navigationTitle(localized(.Common.periodListTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(localized(.Common.actionCancel)) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The content of `PeriodChooser`.
struct PeriodChooserList: View {
    let period: CalendarPeriod
    let choice: PeriodChoice
    let choose: (CalendarPeriod) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(choice.years, id: \.self) { year in
                // Inside of what is scrolled to, so that the year does not touch the bar.
                section(year).padding(.vertical, DS.Spacing.m).id(year)
            }
        }
    }

    private func section(_ year: Int) -> some View {
        let whole = PeriodChoice.period(year: year, today: choice.today)
        let isWhole = period.unit == .year && period.days == whole.days
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: DS.Spacing.s), count: typeSize.isAccessibilitySize ? 2 : 4)
        // Side by side, the largest text would break the year into two lines.
        let heading =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
        return VStack(alignment: .leading, spacing: DS.Spacing.s) {
            heading {
                Text(verbatim: "\(year)")
                    .font(DS.Typography.headline)
                    .foregroundStyle(DS.Palette.text)
                    .accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                cell(localized(.Common.periodWholeYear), isChosen: isWhole) { choose(whole) }
                    .fixedSize()
                    .accessibilityLabel(localized(.Common.periodWholeYearOf(year: "\(year)")))
                    .accessibilityIdentifier("year-\(year)")
            }
            LazyVGrid(columns: columns, spacing: DS.Spacing.s) {
                ForEach(1...12, id: \.self) { month in
                    let chosen = PeriodChoice.period(month: month, of: year, today: choice.today)
                    cell(
                        PeriodText.shortMonth(month), isChosen: period.unit == .month && period.days == chosen.days
                    ) { choose(chosen) }
                    .disabled(!choice.contains(month: month, of: year))
                    .accessibilityLabel(PeriodText.title(chosen, today: choice.today))
                    .accessibilityIdentifier("month-\(year)-\(month)")
                }
            }
        }
    }

    private func cell(_ title: String, isChosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { PeriodCell(title: title, isChosen: isChosen) }
            .buttonStyle(PressableStyle())
            .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct PeriodCell: View {
    let title: String
    let isChosen: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(title)
            .font(DS.Typography.row)
            .lineLimit(1)
            .foregroundStyle(isChosen ? DS.Palette.background : DS.Palette.text)
            .padding(.horizontal, DS.Spacing.m)
            .padding(.vertical, DS.Spacing.s)
            .frame(maxWidth: .infinity, minHeight: DS.Size.touch)
            .background(isChosen ? DS.Palette.text : DS.Palette.surface, in: .rect(cornerRadius: DS.Radius.zone))
            .opacity(isEnabled ? 1 : DS.Opacity.disabled)
            .contentShape(.rect)
    }
}

#if DEBUG
    extension CalendarPeriod {
        /// `-okres tydzien`, `rok`, `2025` or `2025-03` (screenshots). Nil without it.
        static func launched(today: DayNumber) -> CalendarPeriod? {
            let text = UserDefaults.standard.string(forKey: "okres") ?? ""
            switch text {
            case "tydzien": return CalendarPeriod(.week, containing: today)
            case "rok": return CalendarPeriod(.year, containing: today)
            default:
                let parts = text.split(separator: "-").compactMap { Int($0) }
                guard let year = parts.first else { return nil }
                guard parts.count == 2, (1...12).contains(parts[1]) else {
                    return PeriodChoice.period(year: year, today: today)
                }
                return PeriodChoice.period(month: parts[1], of: year, today: today)
            }
        }
    }
#endif
