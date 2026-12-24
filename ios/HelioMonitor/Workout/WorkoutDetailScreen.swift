import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI

/// One saved workout.
struct WorkoutDetailScreen: View {
    let entry: WorkoutEntry
    let editing: WorkoutEditing
    @Environment(\.appData) private var data
    @State private var record: WorkoutRecord?
    /// Name of the place it was at, or of the one in the hours it is named by.
    @State private var place: String?
    @State private var hasFailed = false
    @State private var isAsking = false
    @State private var isChangingTime = false

    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.cards) {
                if let record {
                    WorkoutHeader(
                        entry: entry, place: place,
                        setKind: { kind in Task { await editing.setKind(kind, entry) } },
                        setCompany: { company in Task { await editing.setCompany(company, entry) } },
                        changeTime: { isChangingTime = true })
                    WorkoutRecordView(entry: entry, record: record)
                } else if hasFailed {
                    EmptyState(
                        title: localized(.Workout.detailFailedTitle),
                        message: localized(.Workout.detailFailedMessage),
                        symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry)
                    ) { Task { await load() } }
                } else {
                    ProgressView(localized(.Workout.detailLoading))
                        .tint(DS.Palette.textSecondary.color)
                        .foregroundStyle(DS.Palette.textSecondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(entry.title)
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(localized(.Workout.deleteWorkout), systemImage: "trash") { isAsking = true }
                    .deletionAlert(for: entry, isPresented: $isAsking) { Task { await editing.delete(entry) } }
            }
        }
        .sheet(isPresented: $isChangingTime) {
            if let recorded = entry.recorded {
                WorkoutTimeEditor(recorded: recorded, chosen: entry.start..<(entry.end ?? recorded.upperBound)) {
                    await editing.setWindow($0, entry)
                }
            }
        }
        .task(id: Version(data: strap?.dataVersion, start: entry.start, end: entry.end, kind: entry.kind)) {
            await load()
        }
    }

    /// Read again when any of it changes.
    private struct Version: Equatable {
        let data: Int?
        let start: Int
        let end: Int?
        let kind: WorkoutKindLabel?
    }

    private var subtitle: String {
        let start = Date(timeIntervalSince1970: TimeInterval(entry.start))
        return "\(Wording.moment(start, now: data?.now ?? start)), \(entry.source)"
    }

    private func load() async {
        guard let data else { return }
        do {
            // First, so that the sentence does not change under the reader.
            place = await entry.placeName(in: data)
            record = try await WorkoutRecord.load(entry, from: data.database)
            hasFailed = false
        } catch {
            if !Task.isCancelled { hasFailed = true }
        }
    }
}

extension WorkoutEntry {
    /// Nil when nobody knows, or the place has no name.
    func placeName(in data: AppData) async -> String? {
        let time = start..<max(start + 1, end ?? start)
        if let place = try? await data.database.place(during: time, now: data.now)?.ownName { return place }
        guard kind?.source == .hour else { return nil }
        return try? await data.database.hourRuleName(ofTrainingAt: start, utcOffset: utcOffset)
    }
}

/// What the user can change about a saved workout.
struct WorkoutHeader: View {
    let entry: WorkoutEntry
    /// Name of the place it was at. Nil when nobody knows.
    var place: String?
    let setKind: (WorkoutKind?) -> Void
    let setCompany: (WorkoutCompany?) -> Void
    let changeTime: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RowsCard {
            VStack(alignment: .leading, spacing: 0) {
                KindRow(kind: entry.kind?.kind, place: place, choose: setKind)
                VStack(alignment: .leading, spacing: DS.Spacing.m) {
                    Text(WorkoutText.kindSource(entry.kind, place: place, isImported: entry.isImported)).footnote()
                        .fixedSize(horizontal: false, vertical: true)
                    if entry.kind == nil {
                        NavigationLink(localized(.Workout.addPlace), value: WorkoutScreen.Destination.addPlace)
                            .buttonStyle(SecondaryButtonStyle())
                            .transition(.opacity)
                    }
                }
                .padding(.bottom, DS.Spacing.m)
            }
            .animation(reduceMotion ? nil : DS.Motion.change, value: entry.kind)
            CompanyRow(company: entry.company, choose: setCompany)
            if entry.recorded != nil, let end = entry.end {
                let interval = WorkoutText.interval(entry.start..<end)
                Button(action: changeTime) {
                    ValueRow(localized(.Workout.interval), value: interval, hasChevron: true)
                        .padding(.vertical, DS.Spacing.m)
                        .contentShape(.rect)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(localized(.Workout.intervalSpoken(interval: Wording.spoken(interval))))
            }
        }
    }
}

extension View {
    /// Asks before `entry` is deleted.
    func deletionAlert(
        for entry: WorkoutEntry?, isPresented: Binding<Bool>, delete: @escaping () -> Void
    ) -> some View {
        alert(localized(.Workout.deleteTitle), isPresented: isPresented, presenting: entry) { _ in
            Button(localized(.Workout.delete), role: .destructive, action: delete)
            Button(localized(.Common.actionCancel), role: .cancel) {}
        } message: { entry in
            Text(WorkoutText.deletion(entry))
        }
    }
}

struct WorkoutRecordView: View {
    let entry: WorkoutEntry
    let record: WorkoutRecord
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            if let figures = record.figures {
                WorkoutNumbers(
                    figures: figures, average: entry.phone == nil && !entry.isCut ? entry.averageHeartRate : nil,
                    highest: entry.highestHeartRate)
            }
            if let input = record.input, let figures = record.figures, record.hasHeartRate {
                // A reading a minute, or fewer, says too little about zones and nothing about gaps.
                WorkoutTrace(points: WorkoutTrace.points(input, step: entry.isImported ? 300 : nil))
                if !entry.isImported {
                    CardGroup(title: localized(.Workout.zonesTime)) { WorkoutZones(zones: figures.zones) }
                }
            } else {
                // The strap's numbers for a workout of its own can still be on the way.
                if entry.phone == nil, !entry.isImported, strap.isAwaitingData {
                    LoadingText(title: localized(.Workout.traceLoading), spoken: localized(.Workout.traceLoadingSpoken))
                        .cardSurface()
                } else {
                    Text(missing).lead().cardSurface()
                }
            }
            let facts = facts
            if !facts.isEmpty {
                RowsCard {
                    ForEach(facts, id: \.title) { fact in
                        ValueRow(fact.title, value: fact.value).padding(.vertical, DS.Spacing.m)
                    }
                }
            }
            if let note { CardNote(note) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var missing: String {
        if entry.phone != nil { return localized(.Workout.missingPhone) }
        if entry.isImported { return localized(.Workout.missingZepp) }
        return entry.end == nil
            ? localized(.Workout.missingEnd) : localized(.Workout.missingTrace)
    }

    var facts: [(title: String, value: String)] {
        var facts: [(title: String, value: String)] = []
        if let figures = record.figures {
            if figures.pausedSeconds > 0 {
                facts.append((localized(.Workout.factPauses), WorkoutText.clock(figures.pausedSeconds)))
            }
            if record.hasHeartRate, !entry.isImported, let gaps = WorkoutText.gaps(figures) {
                facts.append((localized(.Workout.factGaps), gaps))
            }
        }
        if let sport = entry.sport {
            facts.append(
                (entry.isImported ? localized(.Workout.factSportZepp) : localized(.Workout.factSportStrap), sport))
        }
        if let distance = entry.distanceMetres {
            facts.append((localized(.Workout.factDistance), WorkoutText.distance(distance)))
        }
        if let phone = entry.phone?.workout, let start = phone.batteryAtStart, let end = phone.batteryAtEnd {
            facts.append((localized(.Workout.factBattery), "\(start)% → \(end)%"))
        }
        if let calories = entry.shownCalories {
            let measured =
                entry.isImported
                ? localized(.Workout.factCaloriesZepp) : localized(.Workout.factCaloriesStrap)
            facts.append(
                (
                    calories.isEstimate ? localized(.Workout.factCaloriesEstimate) : measured,
                    WorkoutText.calories(calories.value, isEstimate: calories.isEstimate)
                ))
        }
        // Effects do not add up, so of a workout in pieces they would be only a part.
        guard entry.strap.count == 1, !entry.isCut, let workout = entry.strap.first else { return facts }
        let summary = workout.summary
        if let effect = workout.effect?.aerobicTrainingEffect ?? summary.aerobicTrainingEffect {
            let value = localized(.Workout.factEffectValue(value: Wording.decimal(effect)))
            facts.append((localized(.Workout.factEffectAerobic), value))
        }
        if let effect = workout.effect?.anaerobicTrainingEffect ?? summary.anaerobicTrainingEffect {
            let value = localized(.Workout.factEffectValue(value: Wording.decimal(effect)))
            facts.append((localized(.Workout.factEffectAnaerobic), value))
        }
        if let load = summary.trainingLoad { facts.append((localized(.Workout.factLoad), "\(load)")) }
        return facts
    }

    private var note: String? {
        if entry.isCut, let recorded = entry.recorded {
            let interval = WorkoutText.interval(recorded)
            return entry.isImported
                ? localized(.Workout.noteCutZepp(interval: interval))
                : localized(.Workout.noteCutStrap(interval: interval))
        }
        if entry.isImported, record.hasHeartRate {
            return localized(.Workout.noteImported)
        }
        if entry.phone == nil, entry.strap.count > 1 {
            return localized(.Workout.split(count: entry.strap.count))
        }
        guard entry.phone != nil, !entry.strap.isEmpty else { return nil }
        return localized(.Workout.noteBoth)
    }
}
