import HelioLanguage
import HelioProtocol
import SwiftUI

/// "Dziś": recovery, what to do today, energy, the night, live heart rate, the background measures and what changes
/// slowly, in this order. Earlier days look the same, only without the live heart rate.
struct TodayScreen: View {
    let openWorkout: () -> Void

    enum Destination: Hashable {
        case recovery
        case measure(Measure)
        case indicator(Indicator)
        case key
    }

    @Environment(\.appData) private var data
    @Environment(StrapModel.self) private var strap
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [Destination]
    /// Nil follows today, also past midnight.
    @State private var chosenDay: CalendarDay?
    @State private var shown: TodayDay?
    @State private var hasFailed = false
    @State private var live = LiveHeartRate()

    /// - Parameters:
    ///   - day: An earlier day to start with.
    ///   - path: Details to start with.
    init(day: CalendarDay? = nil, path: [Destination] = [], openWorkout: @escaping () -> Void) {
        self.openWorkout = openWorkout
        _chosenDay = State(initialValue: day)
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if let shown {
                    content(shown)
                } else if hasFailed {
                    EmptyState(
                        title: localized(.Today.failedTitle),
                        message: localized(.Today.failedMessage),
                        symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry),
                        action: { Task { await load() } }
                    )
                    .padding(DS.Spacing.screen)
                } else {
                    // Also keeps the background: an empty scroll view would be black.
                    ProgressView(localized(.Today.dayLoading))
                        .tint(DS.Palette.textSecondary.color)
                        .foregroundStyle(DS.Palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(DS.Spacing.screen)
                }
            }
            .refreshable { await strap.syncToEnd() }
            .background(DS.Palette.background)
            .navigationTitle(shown?.title ?? localized(.Today.dayToday))
            .freshness(freshness)
            .toolbar { days }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .recovery: if let shown { RecoveryDetail(day: shown, freshness: freshness) }
                case .measure(let measure):
                    if let shown { MeasureDetail(measure: measure, day: shown, freshness: freshness) }
                case .indicator(let indicator):
                    if let shown { IndicatorDetail(indicator: indicator, day: shown, freshness: freshness) }
                case .key: ReplaceKeyScreen()
                }
            }
        }
        #if DEBUG
            // `-wskaznik gotowosc` opens its details (screenshots).
            .onAppear {
                if let name = UserDefaults.standard.string(forKey: "wskaznik"),
                    let indicator = Indicator(rawValue: name)
                {
                    path = [.indicator(indicator)]
                }
            }
        #endif
        .task(id: Load(dataVersion: strap.dataVersion, day: chosenDay)) { await load() }
        // Leaving the tab, opening details or locking the phone ends it.
        .task(id: Listening(isVisible: isLiveVisible, isConnected: strap.isConnected)) {
            if isLiveVisible { await live.follow(strap) }
        }
    }

    // MARK: - Groups

    private func content(_ day: TodayDay) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            FreshnessLine(freshness)
            NavigationLink(value: Destination.recovery) {
                RecoveryCard(state: day.state, history: day.mornings)
            }
            .accessibilityHint(localized(.Today.recoveryHint))
            notice
            NavigationLink(value: Destination.indicator(.readiness)) {
                ReadinessCard(day: day)
            }
            NavigationLink(value: Destination.indicator(.energy)) {
                EnergyCard(day: day)
            }
            RowsCard {
                NavigationLink(value: Destination.indicator(.sleepScore)) {
                    SleepScoreRow(score: day.indicators.sleepScore)
                }
                ForEach([Measure.sleep, .hrv, .restingHeartRate]) { measure in
                    NavigationLink(value: Destination.measure(measure)) {
                        MeasureRow(measure: measure, reading: day.readings[measure], usual: day.norms[measure])
                    }
                }
            }
            if day.isToday {
                Button(action: openWorkout) {
                    LiveHeartRatePanel(
                        beatsPerMinute: live.beatsPerMinute, trace: live.trace, note: live.note,
                        isWaiting: live.isWaiting(for: strap))
                }
            }
            tiles([.stress, .spo2, .skinTemperature], day)
            tiles([.respiration, .steps], day)
            CardGroup(title: localized(.Today.groupForm)) {
                RowsCard {
                    NavigationLink(value: Destination.indicator(.loadFocus)) {
                        LoadFocusRow(focus: day.indicators.loadFocus)
                    }
                    NavigationLink(value: Destination.indicator(.vo2Max)) {
                        VO2MaxRow(result: day.indicators.vo2Max)
                    }
                }
            }
        }
        .buttonStyle(PressableStyle())
        .padding(.horizontal, DS.Spacing.screen)
        .padding(.vertical, DS.Spacing.s)
    }

    /// Next to each other as long as the words fit.
    private func tiles(_ measures: [Measure], _ day: TodayDay) -> some View {
        let layout =
            typeSize >= .xLarge
            ? AnyLayout(VStackLayout(spacing: DS.Spacing.cards)) : AnyLayout(HStackLayout(spacing: DS.Spacing.cards))
        return layout {
            ForEach(measures) { measure in
                NavigationLink(value: Destination.measure(measure)) {
                    MeasureTile(measure: measure, reading: day.readings[measure], usual: day.norms[measure])
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Freshness of the data

    private var now: Date { data?.now ?? .now }

    private var freshness: String {
        guard let lastSync = strap.lastSync else { return localized(.Today.syncNever) }
        return localized(.Today.syncLast(time: Wording.moment(lastSync, now: now)))
    }

    @ViewBuilder private var notice: some View {
        switch TodayNotice(
            problem: strap.problem, lastSync: strap.lastSync, isBusy: strap.isAwaitingData,
            now: now)
        {
        case .problem(let problem):
            StrapProblemView(problem: problem, enterKey: { path = [.key] }, retry: sync)
        case .neverSynced:
            EmptyState(
                title: localized(.Today.noticeNeverSyncedTitle),
                message: localized(.Today.noticeNeverSyncedMessage),
                symbol: "arrow.triangle.2.circlepath", actionTitle: localized(.Today.noticeSync), action: sync)
        case .stale:
            EmptyState(
                title: localized(.Today.noticeStaleTitle),
                message: SyncReminder.retention,
                symbol: "arrow.triangle.2.circlepath", actionTitle: localized(.Today.noticeSync), action: sync)
        case nil: EmptyView()
        }
    }

    private func sync() { Task { await strap.sync() } }

    // MARK: - Days

    @ToolbarContentBuilder private var days: some ToolbarContent {
        if chosenDay != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button(localized(.Today.dayToday)) { chosenDay = nil }
                    .accessibilityLabel(localized(.Today.dayBackLabel))
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button(localized(.Today.dayPrevious), systemImage: "chevron.left") { move(by: -1) }
                .disabled(shown?.hasEarlier != true)
            Button(localized(.Today.dayNext), systemImage: "chevron.right") { move(by: 1) }
                .disabled(shown?.isToday != false)
        }
    }

    private func move(by days: Int) {
        if let shown { chosenDay = shown.neighbour(days) }
    }

    // MARK: - Loading

    private struct Load: Equatable {
        let dataVersion: Int
        let day: CalendarDay?
    }

    private struct Listening: Equatable {
        let isVisible: Bool
        let isConnected: Bool
    }

    private var isLiveVisible: Bool {
        scenePhase == .active && path.isEmpty && chosenDay == nil
    }

    private func load() async {
        guard let data else { return }
        do {
            let day = try await TodayDay.load(chosenDay, from: data.database, now: data.now)
            if Task.isCancelled { return }
            hasFailed = false
            withAnimation(reduceMotion || shown == nil ? nil : DS.Motion.change) { shown = day }
        } catch {
            // Old numbers under a new day would be wrong, and so would "Brak danych".
            if !Task.isCancelled {
                shown = nil
                hasFailed = true
            }
        }
    }
}

/// What stands between the user and fresh data, at most one thing at a time.
enum TodayNotice: Equatable {
    case problem(StrapProblem)
    /// No complete sync yet and none is running.
    case neverSynced
    /// The strap will soon forget data nobody has read.
    case stale

    init?(problem: StrapProblem?, lastSync: Date?, isBusy: Bool, now: Date) {
        if let problem {
            self = .problem(problem)
        } else if isBusy {
            return nil
        } else if let lastSync {
            guard now.timeIntervalSince(lastSync) > SyncReminder.delay else { return nil }
            self = .stale
        } else {
            self = .neverSynced
        }
    }
}
