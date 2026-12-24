import Charts
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import SwiftUI

/// One kind to look at, "without a kind" included.
struct KindChoice: Hashable {
    let kind: WorkoutKind?
}

/// What a list of workouts adds up to. A value nobody knows is left out and counted as missing, never as zero.
struct WorkoutTotals: Equatable {
    var count = 0
    var seconds = 0
    /// Workouts with a known time.
    var timed = 0
    var calories = 0
    /// Workouts with calories, of them estimated ones.
    var counted = 0
    var estimated = 0

    init(_ entries: [WorkoutEntry]) {
        count = entries.count
        for entry in entries {
            if let time = entry.activeSeconds {
                seconds += time
                timed += 1
            }
            if let calories = entry.shownCalories {
                self.calories += calories.value
                counted += 1
                if calories.isEstimate { estimated += 1 }
            }
        }
    }

    /// "9 h 40 min". Nil when no workout has a known time.
    var time: String? { timed == 0 ? nil : Self.duration(seconds) }

    static func duration(_ seconds: Int) -> String {
        let minutes = Int((Double(seconds) / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// "4520 kcal", with "≈" when a part is estimated. Nil when no workout has calories.
    var energy: String? {
        counted == 0
            ? nil : (estimated > 0 ? "≈ " : "") + "\(calories.formatted(.number.locale(Wording.locale))) kcal"
    }

    /// Which workouts the sums are about, when not about all of them.
    var notes: [String] {
        var notes: [String] = []
        if count > 0, timed < count {
            notes.append(localized(.Workout.totalNoteTime(number: "\(timed)", count: count)))
        }
        if count > 0, counted < count {
            notes.append(localized(.Workout.totalNoteCalories(number: "\(counted)", count: count)))
        }
        if estimated > 0 { notes.append(localized(.Workout.totalNoteEstimate(count: estimated))) }
        return notes
    }
}

/// Active minutes of one bar of the chart, of one kind.
struct WorkoutBar: Identifiable, Equatable {
    /// Day of the week or of the month, or the month of the year, from 0.
    let slot: Int
    let kind: WorkoutKind?
    let seconds: Int

    var id: String { "\(slot)-\(kind?.rawValue ?? "")" }

    static func slots(_ period: CalendarPeriod) -> Int { period.unit == .year ? 12 : period.length }

    static func bars(_ entries: [WorkoutEntry], in period: CalendarPeriod) -> [WorkoutBar] {
        var sums: [Int: [WorkoutKind?: Int]] = [:]
        for entry in entries {
            guard let seconds = entry.activeSeconds, period.days.contains(entry.day) else { continue }
            let slot =
                period.unit == .year ? entry.day.month - 1 : entry.day.rawValue - period.days.lowerBound.rawValue
            sums[slot, default: [:]][entry.kind?.kind, default: 0] += seconds
        }
        return sums.sorted { $0.key < $1.key }.flatMap { slot, kinds in
            kindOrder.compactMap { kind in kinds[kind].map { WorkoutBar(slot: slot, kind: kind, seconds: $0) } }
        }
    }

    static let kindOrder: [WorkoutKind?] = WorkoutKind.allCases.map(Optional.some) + [nil]
}

/// Count, time and calories next to each other.
struct WorkoutFigureRow: View {
    let totals: WorkoutTotals
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
            : AnyLayout(HStackLayout(alignment: .top, spacing: DS.Spacing.m))
        layout {
            figure(localized(.Workout.totalWorkouts), "\(totals.count)")
            // Of no workouts there is no time to be missing.
            if totals.count > 0 {
                figure(localized(.Workout.totalTime), totals.time)
                figure(localized(.Workout.totalCalories), totals.energy)
            }
        }
    }

    private func figure(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).footnote()
            Text(value ?? localized(.Common.noData))
                .font(DS.Typography.headline.monospacedDigit())
                .foregroundStyle(value == nil ? DS.Palette.textSecondary : DS.Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The totals of the period, when the training happened, and the kinds, which also filter.
struct WorkoutSummaryCard: View {
    /// All of the period, whatever is chosen.
    let entries: [WorkoutEntry]
    let period: CalendarPeriod
    @Binding var choice: KindChoice?
    /// Nil where the company is no filter.
    var company: Binding<WorkoutCompany?>?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.partnerName) private var partner
    /// The touched bar; it stays after the finger is gone.
    @State private var touched: Int?

    var body: some View {
        let totals = WorkoutTotals(shown)
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            WorkoutFigureRow(totals: totals)
            if shown.contains(where: { $0.activeSeconds != nil }) {
                Text(readout).footnote().fixedSize(horizontal: false, vertical: true)
                chart
            }
            if kinds.count > 1 || choice != nil { legend }
            if let company, entries.contains(where: { $0.company != nil }) { companies(company) }
            ForEach(totals.notes, id: \.self) { note in
                Text(note).footnote().fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardSurface()
        .onChange(of: period.days) { touched = nil }
    }

    private var shown: [WorkoutEntry] { entries.chosen(choice, company?.wrappedValue) }

    private var readout: String {
        guard let touched, touched < WorkoutBar.slots(period) else { return localized(.Workout.chartHint) }
        let seconds = WorkoutBar.bars(shown, in: period).filter { $0.slot == touched }
            .reduce(0) { $0 + $1.seconds }
        let day = Wording.capitalized(spoken(touched))
        return "\(day): \(seconds == 0 ? localized(.Workout.chartRest) : WorkoutTotals.duration(seconds))"
    }

    private var kinds: [WorkoutKind?] {
        WorkoutBar.kindOrder.filter { kind in entries.contains { $0.kind?.kind == kind } }
    }

    private var chart: some View {
        let bars = WorkoutBar.bars(shown, in: period)
        let slots = (0..<WorkoutBar.slots(period)).map(String.init)
        // A year in hours, so that the axis stays short.
        let unit: (name: String, seconds: Double) = period.unit == .year ? ("h", 3600) : ("min", 60)
        return Chart(bars) { bar in
            BarMark(
                x: .value(localized(.Workout.chartWhen), String(bar.slot)),
                y: .value(localized(.Workout.chartTime(unit: unit.name)), Double(bar.seconds) / unit.seconds)
            )
            .foregroundStyle(tint(bar.kind).color)
            .accessibilityLabel("\(spoken(bar.slot)), \(bar.kind.title)")
            .accessibilityValue(WorkoutTotals.duration(bar.seconds))
        }
        .chartXScale(domain: slots)
        .chartReading { (slot: String) in if let slot = Int(slot) { touched = slot } }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let slot = value.as(String.self).flatMap({ Int($0) }), labelled.contains(slot) {
                        Text(label(slot)).foregroundStyle(DS.Palette.textSecondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(DS.Palette.line)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text("\(Wording.axis(number)) \(unit.name)").foregroundStyle(DS.Palette.textSecondary)
                    }
                }
            }
        }
        // The totals are written above; larger labels would leave no room for the bars.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(height: DS.Size.periodChart)
        .accessibilityLabel(localized(.Workout.chartLabel))
    }

    /// The grey of a row without a kind would be lost on the card.
    private func tint(_ kind: WorkoutKind?) -> ColorToken { kind?.tint ?? DS.Palette.textSecondary }

    private var labelled: [Int] {
        switch period.unit {
        case .week: Array(0..<7)
        case .month: Array(stride(from: 0, to: period.length, by: 7))
        case .year: Array(stride(from: 0, to: 12, by: 2))
        }
    }

    private func label(_ slot: Int) -> String {
        switch period.unit {
        case .week: Self.weekdays[slot]
        case .month: "\(slot + 1)"
        case .year: PeriodText.shortMonth(slot + 1)
        }
    }

    private static var weekdays: [String] {
        [
            localized(.Workout.chartWeekdayMonday), localized(.Workout.chartWeekdayTuesday),
            localized(.Workout.chartWeekdayWednesday), localized(.Workout.chartWeekdayThursday),
            localized(.Workout.chartWeekdayFriday), localized(.Workout.chartWeekdaySaturday),
            localized(.Workout.chartWeekdaySunday),
        ]
    }

    private func spoken(_ slot: Int) -> String {
        period.unit == .year
            ? PeriodText.month(slot + 1) : PeriodText.day(period.days.lowerBound + slot)
    }

    /// The colours of the chart with their names; one tap shows only that kind, the next one all again.
    private var legend: some View {
        chips {
            ForEach(kinds, id: \.self) { kind in
                let isChosen = choice == KindChoice(kind: kind)
                let count = entries.chosen(KindChoice(kind: kind), company?.wrappedValue).count
                FilterChip(
                    title: "\(kind.title) \(count)", isChosen: isChosen, isDimmed: choice != nil && !isChosen,
                    spoken: "\(kind.title), \(localized(.Common.countWorkouts(count: count)))",
                    hint: isChosen ? localized(.Workout.filterKindsAllHint) : localized(.Workout.filterKindHint)
                ) {
                    choice = isChosen ? nil : KindChoice(kind: kind)
                } mark: {
                    Circle().fill(tint(kind)).frame(width: DS.Size.dot, height: DS.Size.dot)
                }
            }
        }
    }

    /// All, with the partner, alone. The numbers are of the chosen kind.
    private func companies(_ company: Binding<WorkoutCompany?>) -> some View {
        let chosen = company.wrappedValue
        return chips {
            FilterChip(
                title: localized(.Workout.filterAll), isChosen: chosen == nil, isDimmed: chosen != nil,
                spoken: localized(.Workout.filterAllSpoken), hint: localized(.Workout.filterAllHint)
            ) {
                company.wrappedValue = nil
            } mark: {
            }
            ForEach(WorkoutCompany.allCases, id: \.self) { choice in
                let count = entries.chosen(self.choice, choice).count
                let title = choice.title(partner: partner)
                FilterChip(
                    title: "\(title) \(count)", isChosen: chosen == choice,
                    isDimmed: chosen != nil && chosen != choice,
                    spoken: "\(title), \(localized(.Common.countWorkouts(count: count)))",
                    hint: chosen == choice
                        ? localized(.Workout.filterCompanyAllHint) : localized(.Workout.filterCompanyHint)
                ) {
                    company.wrappedValue = chosen == choice ? nil : choice
                } mark: {
                    Image(systemName: choice.symbol).font(DS.Typography.caption)
                        .foregroundStyle(DS.Palette.textSecondary)
                }
            }
        }
    }

    private func chips(@ViewBuilder _ content: () -> some View) -> some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.xs))
            : AnyLayout(FlowLayout(spacing: DS.Spacing.s))
        return layout { content() }
    }
}

/// One choice of a filter.
private struct FilterChip<Mark: View>: View {
    let title: String
    let isChosen: Bool
    /// Another one is chosen.
    let isDimmed: Bool
    let spoken: String
    let hint: String
    let action: () -> Void
    @ViewBuilder let mark: Mark

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.xs) {
                mark
                Text(title)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, DS.Spacing.m)
            .frame(minHeight: DS.Size.touch)
            .background(isChosen ? DS.Palette.surfaceRaised : DS.Palette.surface, in: .capsule)
            .overlay(Capsule().strokeBorder(DS.Palette.line, lineWidth: DS.Size.hairline))
            .opacity(isDimmed ? DS.Opacity.context : 1)
            .contentShape(.capsule)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(spoken)
        .accessibilityHint(hint)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

extension [WorkoutEntry] {
    /// The ones that fit both. Nil: any.
    func chosen(_ choice: KindChoice?, _ company: WorkoutCompany? = nil) -> [WorkoutEntry] {
        filter { entry in
            (choice.map { $0.kind == entry.kind?.kind } ?? true) && (company.map { $0 == entry.company } ?? true)
        }
    }
}
