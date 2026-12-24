import HelioLanguage
import HelioProtocol
import SwiftUI

/// "Sen": one night at a time, last night first.
struct SleepScreen: View {
    enum Destination: Hashable {
        case measure(Measure, CalendarDay)
        case key
    }

    private enum Phase {
        case loading
        case failed
        case loaded(SleepHistory)
    }

    @Environment(\.appData) private var data
    @Environment(StrapModel.self) private var strap
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.loading
    /// Nil follows today, also after midnight.
    @State private var selection: CalendarDay?
    @State private var path: [Destination] = []
    @State private var isChoosing = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                content.padding(.horizontal, DS.Spacing.screen).padding(.vertical, DS.Spacing.s)
            }
            .background(DS.Palette.background)
            .navigationTitle(localized(.Common.tabSleep))
            .freshness(subtitle)
            .toolbar { steps }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .measure(let measure, let day):
                    if case .loaded(let history) = phase, let vitals = history.night(on: day).vitals {
                        NightMeasureScreen(measure: measure, day: day, today: history.today, vitals: vitals)
                    }
                case .key: ReplaceKeyScreen()
                }
            }
        }
        .sheet(isPresented: $isChoosing) {
            if case .loaded(let history) = phase, let first = history.days.first {
                NightChooser(day: shownDay(history), days: first...history.today, choose: select)
            }
        }
        .task(id: strap.dataVersion) { await load() }
        #if DEBUG
            // `-ekran wybor` opens the calendar (screenshots).
            .onChange(of: isLoaded) { isChoosing = UserDefaults.standard.string(forKey: "ekran") == "wybor" }
        #endif
    }

    private var isLoaded: Bool { if case .loaded = phase { true } else { false } }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView(localized(.Sleep.screenLoading))
                .tint(DS.Palette.textSecondary.color)
                .foregroundStyle(DS.Palette.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.screen)
        case .failed:
            EmptyState(
                title: localized(.Sleep.screenFailedTitle), message: localized(.Sleep.screenFailedMessage),
                symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry)
            ) { Task { await load() } }
        case .loaded(let history):
            nights(history)
        }
    }

    private func nights(_ history: SleepHistory) -> some View {
        let day = shownDay(history)
        let night = history.night(on: day)
        return VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            FreshnessLine(subtitle)
            if history.days.isEmpty {
                missing(SleepGap(isFirstNight: true, isToday: true, wasRead: false), latest: nil)
            } else {
                NightCard(night: night)
                if night.sleep == nil {
                    missing(
                        SleepGap(isFirstNight: false, isToday: night.isToday, wasRead: night.record != nil),
                        latest: night.isToday ? history.latestNight : nil)
                } else {
                    StageCard(night: night)
                }
                if history.days.count > 1 {
                    NightStrip(
                        days: history.days, selected: day, minutesAsleep: history.minutesAsleep, select: select)
                }
                SleepNightView(night: night)
            }
        }
    }

    private func shownDay(_ history: SleepHistory) -> CalendarDay {
        selection.flatMap { history.days.contains($0) ? $0 : nil } ?? history.today
    }

    /// The night before and after, in the same place as the days of "Dziś".
    @ToolbarContentBuilder private var steps: some ToolbarContent {
        if case .loaded(let history) = phase, history.days.count > 1 {
            let index = history.days.firstIndex(of: shownDay(history)) ?? 0
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(localized(.Sleep.stepChoose), systemImage: "calendar") { isChoosing = true }
                    .accessibilityIdentifier("choose-night")
                Button(localized(.Sleep.stepPrevious), systemImage: "chevron.left") { select(history.days[index - 1]) }
                    .disabled(index == 0)
                Button(localized(.Sleep.stepNext), systemImage: "chevron.right") { select(history.days[index + 1]) }
                    .disabled(index + 1 == history.days.count)
            }
        }
    }

    /// Only the newest night can still arrive, so only there the strap matters.
    @ViewBuilder private func missing(_ gap: SleepGap, latest: CalendarDay?) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            if gap.canArrive, let problem = strap.problem {
                StrapProblemView(
                    problem: problem, enterKey: { path = [.key] }, retry: { Task { await strap.sync() } })
            } else if strap.isAwaitingData, !gap.wasRead {
                // A first sync also brings earlier nights, so not only the last one waits.
                SyncAwareEmptyState(
                    title: gap.title, message: gap.message, symbol: "bed.double",
                    loadingTitle: localized(.Sleep.screenLoadingNight))
            } else {
                EmptyState(
                    title: gap.title, message: gap.message, symbol: "bed.double",
                    actionTitle: gap.canArrive ? localized(.Today.noticeSync) : nil
                ) { Task { await strap.sync() } }
            }
            if let latest {
                Button(localized(.Sleep.showLatest)) { select(latest) }.buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private var subtitle: String {
        guard let data, let synced = strap.lastSync else { return localized(.Today.syncNever) }
        return localized(.Today.syncLast(time: Wording.moment(synced, now: data.now)))
    }

    private func select(_ day: CalendarDay) {
        withAnimation(reduceMotion ? nil : DS.Motion.change) {
            if case .loaded(let history) = phase, day == history.today { selection = nil } else { selection = day }
        }
    }

    private func load() async {
        guard let data else { return }
        do {
            phase = .loaded(try await SleepHistory.load(from: data))
        } catch {
            // A newer load took over, or what is on the screen is still right.
            if Task.isCancelled { return }
            if case .loaded = phase { return }
            phase = .failed
        }
    }
}

/// Why there is no night to show.
struct SleepGap: Equatable {
    let isFirstNight: Bool
    let isToday: Bool
    /// The strap reported the day, only without a main sleep.
    let wasRead: Bool

    /// False when waiting for the strap would change nothing.
    var canArrive: Bool { isToday && !wasRead }

    var title: String {
        if isFirstNight { return localized(.Sleep.gapFirstTitle) }
        return isToday ? localized(.Sleep.gapTodayTitle) : localized(.Sleep.gapPastTitle)
    }

    var message: String {
        if isFirstNight { return localized(.Sleep.gapFirstMessage) }
        if wasRead { return localized(.Sleep.gapReadMessage) }
        return isToday
            ? localized(.Sleep.gapTodayMessage)
            : localized(.Sleep.gapPastMessage)
    }
}
