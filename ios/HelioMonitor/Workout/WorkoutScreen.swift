import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI

/// Changes of saved workouts, for the list and the details.
@MainActor struct WorkoutEditing {
    let setKind: (WorkoutKind?, WorkoutEntry) async -> Void
    let setCompany: (WorkoutCompany?, WorkoutEntry) async -> Void
    /// False when it could not be saved.
    let setWindow: (Range<Int>?, WorkoutEntry) async -> Bool
    let delete: (WorkoutEntry) async -> Void

    /// For a list or a detail alone.
    static let none = WorkoutEditing(
        setKind: { _, _ in }, setCompany: { _, _ in }, setWindow: { _, _ in false }, delete: { _ in })
}

/// "Trening": the live heart rate, a workout while it is recorded, and the ones already saved.
struct WorkoutScreen: View {
    enum Destination: Hashable {
        case workout(WorkoutEntry.ID)
        case profile, key, addPlace
    }

    @Environment(\.appData) private var data
    @Environment(StrapModel.self) private var strap
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var recorder: WorkoutRecorder?
    @State private var live = LiveHeartRate()
    @State private var maximum: MaximumHeartRate?
    @State private var loaded: Loaded?
    /// Nil until another one than the current month is chosen.
    @State private var chosenPeriod: CalendarPeriod?
    @State private var choice: KindChoice?
    /// Nil: all, also the ones without a mark.
    @State private var company: WorkoutCompany?
    @State private var hasFailed = false
    @State private var isVisible = false
    @State private var isEnding = false
    @State private var path: [Destination] = []
    /// For the next workout.
    @State private var kind: WorkoutKind?
    @State private var editFailed = false
    @State private var partner: String?

    /// - Parameter recorder: Nil to use the one that belongs to the data.
    init(recorder: WorkoutRecorder? = nil) {
        _recorder = State(initialValue: recorder)
    }

    /// The workouts of one period, and the oldest day that has any.
    private struct Loaded {
        let period: CalendarPeriod
        let history: WorkoutHistory
        let earliest: DayNumber?
    }

    private struct Reading: Equatable {
        let version: Int
        let days: ClosedRange<DayNumber>
    }

    private struct Listening: Equatable {
        let isNeeded: Bool
        let isConnected: Bool
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                Group {
                    if let recorder, let recording = recorder.recording {
                        current(recorder, recording)
                    } else {
                        idle
                    }
                }
                .padding(.horizontal, DS.Spacing.screen)
                .padding(.vertical, DS.Spacing.s)
            }
            .background(DS.Palette.background)
            .navigationTitle(localized(.Workout.title))
            .freshness(subtitle)
            .bottomActions { actions }
            .navigationDestination(for: Destination.self, destination: destination)
            .alert(localized(.Workout.editFailedTitle), isPresented: $editFailed) {
                Button("OK") {}
            } message: {
                Text(localized(.Workout.editFailedMessage))
            }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
        }
        .environment(\.partnerName, partner)
        .sensoryFeedback(trigger: recorder?.recording?.pausedSince == nil) { _, _ in
            recorder?.recording == nil ? nil : .impact
        }
        .task(id: Reading(version: strap.dataVersion, days: period.days)) { await load() }
        // A recorded workout listens by itself, also when nobody looks.
        .task(id: Listening(isNeeded: isListening, isConnected: strap.isConnected)) {
            if isListening { await live.follow(strap) }
        }
        #if DEBUG
            .onAppear { if chosenPeriod == nil { chosenPeriod = .launched(today: today) } }
        #endif
    }

    private var isListening: Bool {
        isVisible && scenePhase == .active && recorder != nil && recorder?.recording == nil
    }

    private var subtitle: String {
        if let recording = recorder?.recording {
            return recording.pausedSince == nil ? localized(.Workout.statusRecording) : localized(.Workout.statusPaused)
        }
        guard let data, let synced = strap.lastSync else { return localized(.Workout.statusNeverSynced) }
        return localized(.Workout.statusSynced(moment: Wording.moment(synced, now: data.now)))
    }

    // MARK: - Parts

    private func current(_ recorder: WorkoutRecorder, _ recording: WorkoutRecording) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            FreshnessLine(subtitle)
            if let failure = recorder.failure { WorkoutWarning(text: failure.message) }
            // Outside of the clock, which would redraw an open menu.
            KindMenu(kind: recorder.kind?.kind) { kind in Task { await recorder.setKind(kind) } }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                WorkoutLiveView(
                    recording: recording, maximum: recorder.maximum, beatsPerMinute: recorder.beatsPerMinute,
                    isConnected: recorder.isConnected, time: recorder.time)
            }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            FreshnessLine(subtitle)
            if let failure = recorder?.failure { WorkoutWarning(text: failure.message) }
            if let problem = strap.problem {
                StrapProblemView(
                    problem: problem, enterKey: { path = [.key] }, retry: { Task { await strap.sync() } })
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    MeasureLabel(measure: .liveHeartRate).accessibilityHidden(true)
                    PulseHeader(
                        beatsPerMinute: live.beatsPerMinute, maximum: maximum,
                        note: live.beatsPerMinute == nil ? live.note : nil, isWaiting: live.isWaiting(for: strap))
                }
                .cardSurface()
                RowsCard { KindRow(kind: kind, detail: localized(.Workout.kindNext)) { kind = $0 } }
            }
            CardGroup(title: localized(.Workout.saved)) { saved }
        }
    }

    /// The history, while it is the one of the chosen period.
    private var history: WorkoutHistory? { loaded?.period.days == period.days ? loaded?.history : nil }

    private var today: DayNumber { day(of: data?.now ?? .now) }

    private func day(of date: Date) -> DayNumber {
        DayNumber(CalendarDay(epochSeconds: Int(date.timeIntervalSince1970), timeZone: .current))
    }

    private var period: CalendarPeriod { chosenPeriod ?? CalendarPeriod(.month, containing: today) }

    @ViewBuilder private var saved: some View {
        let periodBinding = Binding(get: { period }, set: { chosenPeriod = $0 })
        // Without any workout there is nothing to choose a period of.
        if loaded?.earliest != nil {
            CalendarPeriodPicker(period: periodBinding, today: today, earliest: loaded?.earliest)
        }
        if let loaded, history != nil || !hasFailed {
            // The period before stays until the next one is read: an empty screen would lose its place.
            let (history, shown) = (loaded.history, loaded.period)
            let isOld = shown.days != period.days
            // What this period has not is no filter.
            let choice = history.entries.chosen(self.choice).isEmpty ? nil : self.choice
            let company = history.entries.chosen(nil, self.company).isEmpty ? nil : self.company
            Group {
                if !history.entries.isEmpty {
                    WorkoutSummaryCard(
                        entries: history.entries, period: shown,
                        choice: Binding(get: { choice }, set: { self.choice = $0 }),
                        company: Binding(get: { company }, set: { self.company = $0 })
                    )
                    .periodSwipe(periodBinding, today: today, earliest: loaded.earliest)
                }
                WorkoutList(
                    history: history, choice: choice, company: company, now: data?.now ?? .now,
                    emptyText: loaded.earliest == nil
                        ? nil : localized(.Workout.emptyPeriod(period: PeriodText.within(shown, today: today))),
                    editing: editing)
            }
            .allowsHitTesting(!isOld)
        } else if hasFailed {
            EmptyState(
                title: localized(.Workout.listFailedTitle),
                message: localized(.Workout.listFailedMessage),
                symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry)
            ) { Task { await load() } }
        } else {
            ProgressView().tint(DS.Palette.textSecondary.color).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var actions: some View {
        if let recorder, let recording = recorder.recording {
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: DS.Spacing.s)) : AnyLayout(HStackLayout(spacing: DS.Spacing.s))
            layout {
                pause(recorder, isPaused: recording.pausedSince != nil)
                end(recorder)
            }
        } else {
            Button(localized(.Workout.start)) {
                Task {
                    await recorder?.start(kind: kind)
                    if recorder?.recording != nil { kind = nil }
                }
            }
            .buttonStyle(PrimaryButtonStyle(isWide: true))
            .disabled(recorder?.isBusy ?? true)
        }
    }

    private func pause(_ recorder: WorkoutRecorder, isPaused: Bool) -> some View {
        Button(isPaused ? localized(.Workout.resume) : localized(.Workout.pause)) {
            Task { if isPaused { await recorder.resume() } else { await recorder.pause() } }
        }
        .buttonStyle(
            PrimaryButtonStyle(
                isWide: typeSize.isAccessibilitySize, isTall: true,
                fill: isPaused ? DS.Palette.text : DS.Palette.surfaceRaised)
        )
        .disabled(recorder.isBusy)
    }

    private func end(_ recorder: WorkoutRecorder) -> some View {
        Button(localized(.Workout.finish)) { isEnding = true }
            .buttonStyle(PrimaryButtonStyle(isWide: true, fill: DS.Palette.heartRate))
            .disabled(recorder.isBusy)
            // Not a dialog at the button: its glass over the white button hid the text.
            .alert(localized(.Workout.finishTitle), isPresented: $isEnding) {
                Button(localized(.Workout.finishSave)) { Task { await finish(recorder) } }
                Button(localized(.Workout.finishDiscard), role: .destructive) { Task { await recorder.discard() } }
                Button(localized(.Workout.finishKeep), role: .cancel) {}
            }
    }

    @ViewBuilder private func destination(_ destination: Destination) -> some View {
        switch destination {
        case .workout(let id):
            if let entry = history?[id] {
                WorkoutDetailScreen(entry: entry, editing: editing)
            }
        case .profile: ProfileScreen()
        case .key: ReplaceKeyScreen()
        case .addPlace: PlacesScreen(startsAdding: true)
        }
    }

    // MARK: - Work

    private func finish(_ recorder: WorkoutRecorder) async {
        guard let start = await recorder.finish() else { return }
        // The list has to show the period of the workout, which may have started before midnight.
        chosenPeriod = CalendarPeriod(
            period.unit, containing: day(of: Date(timeIntervalSince1970: TimeInterval(start))))
        choice = nil
        company = nil
        await load()
        path = [.workout(WorkoutEntry.ID(isPhone: true, start: start))]
        await strap.refresh()
    }

    private var editing: WorkoutEditing {
        WorkoutEditing(
            setKind: { kind, entry in
                _ = await change { try await $0.setKind(kind, source: .manual, of: entry.reference) }
            },
            setCompany: { company, entry in
                _ = await change {
                    try await $0.setCompany(
                        company, of: entry.reference, alsoRecordedAt: entry.phone == nil ? [] : entry.strapStarts)
                }
            },
            setWindow: { window, entry in
                // The sheet says it when this fails.
                let isSaved = await change(isQuiet: true) {
                    try await $0.setWindow(window, of: entry.reference)
                    await updateResults(in: $0)
                }
                if isSaved { await strap.refresh() }
                return isSaved
            },
            delete: { entry in
                let isDeleted = await change {
                    try await $0.deleteWorkout(
                        phone: entry.phone?.workout.startTime, strap: entry.strapStarts)
                    // Gone at once: the results of all days since then may take a moment.
                    if let old = loaded {
                        loaded = Loaded(
                            period: old.period, history: old.history.without(entry.id), earliest: old.earliest)
                    }
                    path = []
                    await updateResults(in: $0)
                }
                if isDeleted { await strap.refresh() }
            })
    }

    /// Without the results of the day nothing tells a walk from a training, and the list would show both for a moment.
    private func updateResults(in database: HelioDatabase) async {
        if let data { try? await database.updateDailyResults(now: data.now) }
    }

    /// Changes the database and shows the list as it is then.
    private func change(isQuiet: Bool = false, _ work: (HelioDatabase) async throws -> Void) async -> Bool {
        guard let data else { return false }
        do {
            try await work(data.database)
        } catch {
            editFailed = !isQuiet
            return false
        }
        await load()
        return true
    }

    private func load() async {
        guard let data else { return }
        let recorder = recorder ?? WorkoutRecorder.recorder(for: data, strap: strap)
        await recorder.restore()
        self.recorder = recorder
        let today = CalendarDay(epochSeconds: Int(data.now.timeIntervalSince1970), timeZone: .current)
        maximum = try? await data.database.maximumHeartRate(on: today)
        // What is shown stays when the database cannot be read.
        if let name = try? await data.database.partnerName() as String?? { partner = name }
        let period = period
        do {
            let history = try await WorkoutHistory.load(from: data, days: period.days)
            let earliest = try await data.database.firstWorkoutDay().map(DayNumber.init)
            // Another period may have been chosen meanwhile.
            guard period.days == self.period.days else { return }
            loaded = Loaded(period: period, history: history, earliest: earliest)
            hasFailed = false
        } catch {
            // What is on the screen is still right.
            if !Task.isCancelled, history == nil { hasFailed = true }
        }
    }
}

/// Something the user should know although the workout goes on.
struct WorkoutWarning: View {
    let text: String

    var body: some View {
        FactRow(text, symbol: "exclamationmark.triangle").cardSurface()
    }
}

/// Saved workouts, newest first.
struct WorkoutList: View {
    let history: WorkoutHistory
    var choice: KindChoice?
    var company: WorkoutCompany?
    let now: Date
    /// Said when the period has no workout. Nil: there is none at all.
    var emptyText: String?
    var editing = WorkoutEditing.none
    @Environment(StrapModel.self) private var strap: StrapModel?
    @State private var isAsking = false
    /// The one to delete.
    @State private var chosen: WorkoutEntry?

    var body: some View {
        let entries = history.entries.chosen(choice, company)
        if entries.isEmpty {
            if !history.entries.isEmpty {
                Text(localized(.Workout.listEmptyFiltered)).lead().cardSurface()
            } else if strap.isAwaitingData {
                LoadingText(title: localized(.Workout.listLoading), spoken: localized(.Workout.listLoadingSpoken))
                    .cardSurface()
            } else {
                Text(
                    emptyText
                        ?? localized(.Workout.listEmpty)
                )
                .lead()
                .cardSurface()
            }
        } else {
            RowsCard {
                ForEach(entries) { entry in
                    NavigationLink(value: WorkoutScreen.Destination.workout(entry.id)) { WorkoutRow(entry, now: now) }
                        .buttonStyle(PressableStyle())
                        .contextMenu {
                            Section(localized(.Workout.company)) {
                                CompanyMenuItems(company: entry.company) { company in
                                    Task { await editing.setCompany(company, entry) }
                                }
                            }
                            Menu(localized(.Workout.kindPicker), systemImage: "tag") {
                                KindPicker(kind: entry.kind?.kind) { kind in
                                    Task { await editing.setKind(kind, entry) }
                                }
                                .pickerStyle(.inline)
                            }
                            Button(localized(.Workout.deleteWorkout), systemImage: "trash", role: .destructive) {
                                chosen = entry
                                isAsking = true
                            }
                        }
                }
            }
            .deletionAlert(for: chosen, isPresented: $isAsking) {
                if let chosen { Task { await editing.delete(chosen) } }
            }
            CardNote(WorkoutText.listHint(unnamed: entries.count { $0.kind == nil }))
        }
        if let note = WorkoutText.listNote(hidden: history.hiddenCount) { CardNote(note) }
    }
}

private struct WorkoutRow: View {
    let entry: WorkoutEntry
    let now: Date
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.partnerName) private var partner

    init(_ entry: WorkoutEntry, now: Date) {
        self.entry = entry
        self.now = now
    }

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Spacing.m))
        HStack(spacing: DS.Spacing.m) {
            if !typeSize.isAccessibilitySize { KindEmblem(kind: entry.kind?.kind) }
            layout {
                if typeSize.isAccessibilitySize { KindEmblem(kind: entry.kind?.kind) }
                VStack(alignment: .leading, spacing: 0) {
                    title.font(DS.Typography.row).foregroundStyle(DS.Palette.text)
                    if let sport = entry.unusualSport { Text(sport).footnote() }
                    Text("\(moment), \(entry.source)").footnote()
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 0) {
                    Text(entry.activeSeconds.map(WorkoutText.clock) ?? localized(.Workout.rowTimeUnknown))
                        .font(DS.Typography.headline.monospacedDigit())
                        .foregroundStyle(entry.activeSeconds == nil ? DS.Palette.textSecondary : DS.Palette.workout)
                    Text(WorkoutText.average(entry.averageHeartRate)).footnote()
                    if let calories = entry.shownCalories {
                        Text(WorkoutText.calories(calories.value, isEstimate: calories.isEstimate)).footnote()
                    }
                }
            }
            Chevron()
        }
        .padding(.vertical, DS.Spacing.m)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WorkoutText.spoken(entry, moment: moment, partner: partner))
    }

    /// The sign of the company only when it is marked.
    private var title: Text {
        guard let company = entry.company else { return Text(entry.title) }
        let sign = Text(Image(systemName: company.symbol)).font(DS.Typography.caption)
            .foregroundStyle(DS.Palette.textSecondary)
        return Text("\(entry.title)  \(sign)")
    }

    private var moment: String {
        Wording.moment(Date(timeIntervalSince1970: TimeInterval(entry.start)), now: now)
    }
}
