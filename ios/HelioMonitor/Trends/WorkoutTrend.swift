import HelioAnalytics
import HelioLanguage
import HelioProtocol
import SwiftUI

/// Workouts of a period and of the same part of the one before, summed as the list of workouts sums them.
struct WorkoutTrendPeriod {
    let entries: [WorkoutEntry]
    /// Nil when the period before is older than any data.
    let previous: WorkoutTotals?

    init(_ all: [WorkoutEntry], period: CalendarPeriod, today: DayNumber, earliest: DayNumber?) {
        entries = all.filter { period.days.contains($0.day) }
        // A workout of today is complete once it is saved, so today counts.
        previous = period.comparisonDays(today: today, upTo: today).flatMap { days in
            guard let earliest, earliest <= days.upperBound else { return nil }
            return WorkoutTotals(all.filter { days.contains($0.day) })
        }
    }

    /// "Treningi +2, czas +1 h 20 min, kalorie −300 kcal wobec poprzedniego miesiąca". A sum that does not cover all
    /// workouts is not compared.
    func comparison(_ period: CalendarPeriod, today: DayNumber) -> String {
        guard let previous else { return period.unit.noPrevious }
        let current = WorkoutTotals(entries)
        func signed(_ difference: Int, _ text: (Int) -> String) -> String {
            difference == 0
                ? localized(.Trends.comparisonNoChangeInline) : (difference > 0 ? "+" : "−") + text(abs(difference))
        }
        var parts = [
            localized(.Trends.workoutsChangeCount(change: signed(current.count - previous.count) { "\($0)" }))
        ]
        if current.timed == current.count, previous.timed == previous.count {
            parts.append(
                localized(
                    .Trends.workoutsChangeTime(
                        change: signed(current.seconds - previous.seconds, WorkoutTotals.duration))))
        }
        if current.counted == current.count, previous.counted == previous.count {
            let mark = current.estimated + previous.estimated > 0 ? "≈ " : ""
            let difference = signed(current.calories - previous.calories) {
                "\($0.formatted(.number.locale(Wording.locale))) kcal"
            }
            parts.append(localized(.Trends.workoutsChangeCalories(change: "\(mark)\(difference)")))
        }
        return Wording.capitalized("\(parts.joined(separator: ", ")) \(period.against(today: today))")
    }
}

/// The workouts on the list of trends.
struct WorkoutTrendCard: View {
    let entries: [WorkoutEntry]
    let period: CalendarPeriod
    let today: DayNumber
    let earliest: DayNumber?

    var body: some View {
        let shown = WorkoutTrendPeriod(entries, period: period, today: today, earliest: earliest)
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            SymbolLabel(title: localized(.Trends.workoutsTitle), symbol: "figure.run", tint: DS.Palette.workout)
            if shown.entries.isEmpty {
                Text(localized(.Trends.workoutsNone(period: PeriodText.within(period, today: today)))).footnote()
            } else {
                WorkoutFigureRow(totals: WorkoutTotals(shown.entries))
            }
            Text(shown.comparison(period, today: today)).footnote().fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
        .accessibilityElement(children: .combine)
    }
}

/// When the training happened and how much of each kind.
struct WorkoutTrendScreen: View {
    let entries: [WorkoutEntry]
    @Binding var period: CalendarPeriod
    let today: DayNumber
    let earliest: DayNumber?
    @State private var choice: KindChoice?

    var body: some View {
        let shown = WorkoutTrendPeriod(entries, period: period, today: today, earliest: earliest)
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                CalendarPeriodPicker(period: $period, today: today, earliest: earliest, swipes: false)
                if shown.entries.isEmpty {
                    Text(localized(.Trends.workoutsNone(period: PeriodText.within(period, today: today)))).lead()
                        .cardSurface()
                } else {
                    // A kind that this period has not is no filter.
                    let choice = shown.entries.chosen(self.choice).isEmpty ? nil : self.choice
                    WorkoutSummaryCard(
                        entries: shown.entries, period: period,
                        choice: Binding(get: { choice }, set: { self.choice = $0 })
                    )
                    CardGroup(title: localized(.Trends.workoutsKinds)) { kinds(shown.entries) }
                }
                CardNote(shown.comparison(period, today: today))
            }
            .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(localized(.Trends.workoutsTitle))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func kinds(_ entries: [WorkoutEntry]) -> some View {
        ForEach(WorkoutBar.kindOrder.filter { kind in entries.contains { $0.kind?.kind == kind } }, id: \.self) {
            kind in
            let totals = WorkoutTotals(entries.chosen(KindChoice(kind: kind)))
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                HStack(spacing: DS.Spacing.m) {
                    KindEmblem(kind: kind)
                    Text(kind.title).font(DS.Typography.row).foregroundStyle(DS.Palette.text)
                }
                WorkoutFigureRow(totals: totals)
            }
            .cardSurface()
            .accessibilityElement(children: .combine)
        }
    }
}
