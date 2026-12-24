import HelioAnalytics
import HelioLanguage
import SwiftUI

/// The "Trendy" tab: every measure with its average and shape over the chosen time.
struct TrendsScreen: View {
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    /// Nil until another one than the current month is chosen. The same for every measure.
    @State private var chosenPeriod: CalendarPeriod?
    @State private var history: TrendHistory?
    @State private var workouts: WorkoutHistory?
    @State private var hasFailed = false
    @State private var attempt = 0
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var path: [Route] = []

    enum Route: Hashable {
        case measure(TrendKind)
        case workouts
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                    FreshnessLine(subtitle)
                    if let problem = strap.problem {
                        StrapProblemView(problem: problem, retry: { Task { await strap.sync() } })
                    }
                    if let history, let workouts {
                        if history.isEmpty, workouts.entries.isEmpty { empty } else { measures(history, workouts) }
                    } else if hasFailed {
                        EmptyState(
                            title: localized(.Trends.screenFailedTitle),
                            message: localized(.Trends.screenFailedMessage),
                            symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry),
                            action: { attempt += 1 })
                    } else {
                        ProgressView(localized(.Trends.dayLoading)).frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, DS.Spacing.screen)
                .padding(.vertical, DS.Spacing.s)
            }
            .background(DS.Palette.background)
            .navigationTitle(localized(.Trends.title))
            .freshness(subtitle)
            .toolbar {
                Button(localized(.Trends.screenImport), systemImage: "square.and.arrow.down") { isImporting = true }
                    .accessibilityIdentifier("import")
                Button(localized(.Trends.export), systemImage: "square.and.arrow.up") { isExporting = true }
                    .disabled(history?.isEmpty ?? true)
                    .accessibilityIdentifier("export")
            }
            .navigationDestination(for: Route.self, destination: destination)
        }
        .sheet(isPresented: $isExporting) {
            ExportScreen(ExportRequest(kinds: Set(TrendKind.allCases), span: .all))
        }
        .sheet(isPresented: $isImporting) {
            NavigationStack {
                ImportScreen()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localized(.Trends.screenClose)) { isImporting = false }
                        }
                    }
            }
        }
        .task(id: [strap.dataVersion, attempt]) { await load() }
        #if DEBUG
            // `-miara hrv` opens a chart, `-ekran eksport` the export, `-ekran import` the import (screenshots).
            .onAppear {
                let defaults = UserDefaults.standard
                let measure = defaults.string(forKey: "miara") ?? ""
                if let kind = TrendKind(rawValue: measure) { path = [.measure(kind)] }
                if measure == "treningi" { path = [.workouts] }
                if let data { chosenPeriod = .launched(today: DayClock().day(of: data.now)) }
                isExporting = defaults.string(forKey: "ekran") == "eksport"
                isImporting = defaults.string(forKey: "ekran") == "import"
            }
        #endif
    }

    private var subtitle: String {
        guard let data, let synced = strap.lastSync else { return localized(.Today.syncNever) }
        return localized(.Today.syncLast(time: Wording.moment(synced, now: data.now)))
    }

    private func load() async {
        guard let data else { return }
        do {
            let loaded = try await TrendHistory.load(from: data.database, now: data.now, shownDays: nil)
            // The same list as in "Trening", so the sums agree.
            let trainings = try await WorkoutHistory.load(from: data)
            if Task.isCancelled { return }
            history = loaded
            workouts = trainings
            hasFailed = false
        } catch {
            if !Task.isCancelled { hasFailed = history == nil }
        }
    }

    private var empty: some View {
        SyncAwareEmptyState(
            title: localized(.Trends.screenEmptyTitle),
            message: localized(.Trends.screenEmptyMessage),
            symbol: "chart.xyaxis.line")
    }

    private var today: DayNumber { history?.today ?? DayClock().day(of: data?.now ?? .now) }

    private var period: Binding<CalendarPeriod> {
        Binding {
            chosenPeriod ?? CalendarPeriod(.month, containing: today)
        } set: {
            chosenPeriod = $0
        }
    }

    private var earliest: DayNumber? {
        [history?.earliest, workouts?.entries.last?.day].compactMap(\.self).min()
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        if let history, let workouts {
            switch route {
            case .measure(let kind):
                TrendDetail(series: history.series(kind), period: period, today: today, earliest: earliest)
            case .workouts:
                WorkoutTrendScreen(entries: workouts.entries, period: period, today: today, earliest: earliest)
            }
        }
    }

    @ViewBuilder private func measures(_ history: TrendHistory, _ workouts: WorkoutHistory) -> some View {
        CalendarPeriodPicker(period: period, today: today, earliest: earliest)
        ForEach(TrendKind.Group.allCases) { group in
            CardGroup(title: group.title) {
                if group == .training {
                    NavigationLink(value: Route.workouts) {
                        WorkoutTrendCard(
                            entries: workouts.entries, period: period.wrappedValue, today: today, earliest: earliest)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("trend-treningi")
                }
                ForEach(group.kinds) { kind in
                    NavigationLink(value: Route.measure(kind)) {
                        TrendCard(series: history.series(kind), period: period.wrappedValue, today: today)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("trend-\(kind.rawValue)")
                }
            }
        }
        CardNote(localized(.Trends.screenNote))
    }
}

/// Symbol and name of what a trend is about.
struct TrendLabel: View {
    let kind: TrendKind

    var body: some View {
        SymbolLabel(title: kind.title, symbol: kind.symbol, tint: kind.tint)
    }
}

/// Average of the period on the left, its shape on the right.
struct TrendCard: View {
    let series: TrendSeries
    let period: CalendarPeriod
    let today: DayNumber
    @Environment(StrapModel.self) private var strap: StrapModel?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: DS.Spacing.l))
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            TrendLabel(kind: series.kind)
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    MeasureValue(reading: reading, font: DS.Typography.valueLarge)
                    Text(Wording.capitalized(footnote)).footnote()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                TrendTrace(series: series, period: period)
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : DS.Size.traceWidth)
            }
            if let comparison { Text(comparison).footnote().fixedSize(horizontal: false, vertical: true) }
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                series.kind.title, reading?.spoken ?? strap.missing(localized(.Common.noDataInline)), footnote,
                comparison,
            ]
            .compactMap(\.self).joined(separator: ", "))
    }

    private var summary: TrendSummary? { series.summary(in: period.days) }
    private var comparison: String? { series.comparison(of: period, today: today) }
    private var reading: MeasureReading? { summary.map { series.kind.reading($0.average, norm: series.norm) } }

    private var footnote: String {
        guard let reading else {
            if strap.isAwaitingData { return localized(.Trends.cardInPeriod) }
            return series.days(in: period.days).contains { $0.value != nil }
                ? localized(.Trends.cardPartialOnly) : localized(.Trends.cardInPeriod)
        }
        return reading.norm.map { localized(.Trends.cardAverage(status: $0.status.label)) }
            ?? localized(series.kind == .form ? .Trends.cardAveragePlain : .Trends.cardAverageUnknown)
    }
}
