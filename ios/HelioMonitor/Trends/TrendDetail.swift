import HelioAnalytics
import HelioLanguage
import SwiftUI

/// One measure over a week, a month or a year: the average of the period, or the point the user touched.
struct TrendDetail: View {
    let series: TrendSeries
    @Binding var period: CalendarPeriod
    let today: DayNumber
    /// The oldest day of any measure, so that the same periods are offered for all of them.
    let earliest: DayNumber?
    @State private var chosen: DayNumber?
    @State private var measurements: DayNumber?
    @State private var isExporting = false

    private var kind: TrendKind { series.kind }
    private var points: [TrendDay] { series.points(in: period) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                if series.isEmpty {
                    SyncAwareEmptyState(title: localized(.Common.noData), message: missing, symbol: kind.symbol)
                } else {
                    CalendarPeriodPicker(period: $period, today: today, earliest: earliest, swipes: false)
                    chart
                    selection
                }
                about.padding(.horizontal, DS.Spacing.l).padding(.top, DS.Spacing.s)
            }
            .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(localized(.Trends.export), systemImage: "square.and.arrow.up") { isExporting = true }
                .disabled(series.isEmpty)
        }
        .sheet(isPresented: $isExporting) { ExportScreen(ExportRequest(kinds: [kind], span: .all)) }
        .navigationDestination(item: $measurements) { DayMeasurementsScreen(series: series, today: today, day: $0) }
        .onChange(of: period.days) { chosen = nil }
        #if DEBUG
            // `-ekran pomiary` with `-miara` (screenshots).
            .onAppear {
                if UserDefaults.standard.string(forKey: "ekran") == "pomiary" { measurements = series.latest?.day }
            }
        #endif
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.l) {
            TrendReading(series: series, period: period, today: today, chosen: chosen)
                .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
            if points.contains(where: { $0.value != nil }) {
                TrendPlot(series: series, period: period, today: today, chosen: $chosen)
                ChartKey(
                    unit: kind.axisUnit, norm: series.norm.map(kind.text),
                    hasGaps: !kind.isTotal && points.contains { $0.fullValue == nil && $0.day <= today })
                if period.unit == .year {
                    Text(localized(kind.isTotal ? .Trends.barWeekly : .Trends.pointWeekly)).footnote()
                }
            }
        }
        .cardSurface()
    }

    // MARK: - One point

    /// Fingers are wider than a point on a long chart, so the ones next to it are one tap away.
    @ViewBuilder private var selection: some View {
        if points.contains(where: { $0.value != nil }) {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                if let note = chosen.flatMap(series.day)?.note, period.unit != .year { Text(note).footnote() }
                HStack(spacing: DS.Spacing.s) {
                    StepButton.previous(localized(period.unit == .year ? .Trends.previousWeek : .Trends.previousDay)) {
                        step(-1)
                    }
                    .disabled(chosen != nil && chosen == points.first?.day)
                    Group {
                        if chosen == nil {
                            Text(localized(period.unit == .year ? .Trends.chooseWeek : .Trends.chooseDay)).footnote()
                                .multilineTextAlignment(.center)
                        } else {
                            Button(localized(.Trends.showAverage)) { chosen = nil }.buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    StepButton.next(localized(period.unit == .year ? .Trends.nextWeek : .Trends.nextDay)) { step(1) }
                        .disabled(chosen == nil || chosen == points.last?.day)
                }
                if period.unit == .year {
                    if let chosen {
                        Button(localized(.Trends.showWeek)) { period = CalendarPeriod(.week, containing: chosen) }
                            .buttonStyle(SecondaryButtonStyle())
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    Button {
                        measurements = rawDay
                    } label: {
                        ValueRow(
                            kind.measurementsTitle,
                            value: rawDay.flatMap(series.day).map { Wording.day($0.date, today: today) },
                            hasChevron: true
                        )
                        .cardSurface()
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(rawDay == nil)
                    .accessibilityIdentifier("measurements")
                }
            }
        }
    }

    private var rawDay: DayNumber? { chosen ?? points.last { $0.value != nil }?.day }

    /// The first step picks the newest point with data.
    private func step(_ steps: Int) {
        let all = points
        guard let chosen, let index = all.firstIndex(where: { $0.day == chosen }) else {
            chosen = all.last { $0.value != nil }?.day
            return
        }
        if all.indices.contains(index + steps) { self.chosen = all[index + steps].day }
    }

    // MARK: - Words

    private var about: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Text(kind.explanation).lead()
            if let norm = series.norm {
                Text(localized(.Trends.aboutBand(range: kind.text(norm)))).footnote()
            } else if kind != .form, !series.isEmpty {
                Text(localized(.Trends.aboutBandPending)).footnote()
            }
            if kind == .restingHeartRate {
                Text(localized(.Trends.aboutRestingHeartRate))
                    .footnote()
            }
            if kind.isTotal || kind.group != .night {
                Text(localized(.Trends.aboutPartial)).footnote()
            }
            Text(localized(.Trends.aboutEstimates)).footnote()
        }
    }

    private var missing: String {
        switch kind {
        case .recovery: localized(.Trends.missingRecovery)
        case .sleep, .hrv, .restingHeartRate, .skinTemperature, .respiration, .spo2:
            localized(.Trends.missingNight)
        case .heartRate, .stress, .steps: localized(.Trends.missingDay)
        case .readiness: localized(.Trends.missingReadiness)
        case .energy: localized(.Trends.missingEnergy)
        case .sleepScore: localized(.Trends.missingSleepScore)
        case .load: localized(.Trends.missingLoad)
        case .form: localized(.Trends.missingForm)
        }
    }
}

/// The number above the chart, where the finger does not cover it.
struct TrendReading: View {
    let series: TrendSeries
    let period: CalendarPeriod
    let today: DayNumber
    let chosen: DayNumber?
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SymbolLabel(title: title, symbol: series.kind.symbol, tint: series.kind.tint)
            MeasureValue(reading: reading, font: DS.Typography.valueLarge)
            Group {
                Text(reading == nil ? strap.missing(status) : status)
                // Keeps its place under a chosen point, so the chart does not move away from the finger.
                if let line = series.comparison(of: period, today: today) { Text(line).opacity(point == nil ? 1 : 0) }
            }
            .font(DS.Typography.caption)
            .foregroundStyle(DS.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(
            Wording.spoken(
                [reading?.spoken ?? strap.missing(localized(.Common.noDataInline)), status, comparison].compactMap(
                    \.self
                )
                .joined(separator: ", "))
        )
        .accessibilityIdentifier("trend-reading")
    }

    private var point: TrendDay? {
        chosen.flatMap { chosen in series.points(in: period).first { $0.day == chosen } }
    }
    private var summary: TrendSummary? { series.summary(in: period.days) }
    var comparison: String? { point == nil ? series.comparison(of: period, today: today) : nil }

    var title: String {
        if let point {
            return period.unit == .year
                ? localized(
                    .Trends.readingWeek(
                        week: PeriodText.title(CalendarPeriod(.week, containing: point.day), today: today)))
                : Wording.capitalized(Wording.day(point.date, today: today))
        }
        let name = PeriodText.title(period, today: today)
        // A month is a common noun in Polish, "Średnia, grudzień 2026", and a proper one in English.
        let isLowercased = period.unit == .month && Wording.locale.language.languageCode == .polish
        return localized(.Trends.readingAverage(period: isLowercased ? name.lowercased() : name))
    }

    var reading: MeasureReading? {
        let value = point == nil ? summary?.average : point?.value
        return value.map { series.kind.reading($0, norm: series.norm) }
    }

    var status: String {
        if let point {
            guard point.value != nil else {
                return localized(period.unit == .year ? .Trends.statusWeekNone : .Trends.statusDayNone)
            }
            if point.isPartial { return localized(.Trends.statusPartial) }
            guard let norm = reading?.norm else {
                return localized(series.kind == .form ? .Trends.statusDayEnd : .Trends.statusNormUnknown)
            }
            return Wording.capitalized(norm.status.label)
        }
        guard let summary else { return localized(.Trends.statusNoFullDays) }
        // Of the days that have come.
        let passed = min(period.days.upperBound, today).rawValue - period.days.lowerBound.rawValue + 1
        let days = localized(.Trends.statusOfDays(count: passed))
        return series.kind == .form
            ? localized(
                .Trends.statusFromTo(
                    low: series.kind.text(summary.range.lowerBound), high: series.kind.text(summary.range.upperBound),
                    measured: summary.days, days: days))
            : localized(.Trends.statusRange(range: series.kind.text(summary.range), measured: summary.days, days: days))
    }
}
