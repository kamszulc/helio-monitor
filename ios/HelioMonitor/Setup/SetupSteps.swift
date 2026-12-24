import HelioLanguage
import HelioProtocol
import HelioStore
import SwiftUI

struct WelcomeStep: View {
    let hasKey: Bool
    let start: () -> Void
    let showDemo: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.xl) {
                MeasureSymbols()
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    Text("Helio Monitor")
                        .font(DS.Typography.title)
                        .foregroundStyle(DS.Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(localized(.Setup.welcomeLead)).lead()
                }
                RowsCard {
                    Group {
                        FactRow(localized(.Setup.welcomePrepare), symbol: "checklist")
                        FactRow(
                            localized(.Setup.welcomePrivate),
                            symbol: "lock")
                        FactRow(localized(.Setup.welcomeEstimates), symbol: "info.circle")
                    }
                    .padding(.vertical, DS.Spacing.m)
                }
                if typeSize.isAccessibilitySize { demoButton }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.screen)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(DS.Palette.background)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .bottomActions {
            Button(hasKey ? localized(.Setup.welcomeFinish) : localized(.Setup.welcomeStart), action: start)
                .buttonStyle(PrimaryButtonStyle(isWide: true))
            if !typeSize.isAccessibilitySize { demoButton }
        }
    }

    private var demoButton: some View {
        Button(localized(.Setup.welcomeDemo), action: showDemo)
            .buttonStyle(SecondaryButtonStyle(isWide: !typeSize.isAccessibilitySize))
    }
}

/// The first four measures of "Dziś" in their colours: what the app is about.
private struct MeasureSymbols: View {
    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            ForEach([Measure.recovery, .sleep, .hrv, .restingHeartRate]) { measure in
                Image(systemName: measure.symbol)
                    .foregroundStyle(measure.tint)
                    .frame(width: DS.Size.emblem, height: DS.Size.emblem)
                    .background(DS.Palette.surface, in: .rect(cornerRadius: DS.Radius.zone))
            }
        }
        .font(DS.Typography.valueLarge)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.top, DS.Spacing.xxl)
        .accessibilityHidden(true)
    }
}

struct KeyStep: View {
    @Binding var newKey: AuthKey?
    let next: () -> Void
    @Environment(StrapModel.self) private var strap
    @State private var entry = KeyEntry()
    @State private var isReplacing = false

    var body: some View {
        StepScreen(title: localized(.Setup.keyTitle)) {
            if hasKey {
                EmptyState(
                    title: localized(.Setup.keyPresentTitle), message: localized(.Setup.keyPresentMessage),
                    symbol: "key")
                Button(localized(.Setup.keyOther)) {
                    newKey = nil
                    isReplacing = true
                }
                .buttonStyle(SecondaryButtonStyle())
            } else {
                Text(localized(.Setup.keyLead)).lead()
                KeyField(entry: $entry, submit: submit)
                RowsCard {
                    Group {
                        FactRow(
                            localized(.Setup.keyTool),
                            symbol: "desktopcomputer")
                        FactRow(localized(.Setup.keyKeychain), symbol: "lock")
                        FactRow(localized(.Setup.keyNoPassword), symbol: "hand.raised")
                    }
                    .padding(.vertical, DS.Spacing.m)
                }
            }
        } actions: {
            Button(localized(.Setup.next), action: hasKey ? next : submit)
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(!hasKey && entry.key == nil)
        }
    }

    private var hasKey: Bool { newKey != nil || strap.hasKey && !isReplacing }

    private func submit() {
        guard let key = entry.key else { return }
        newKey = key
        entry.forget()
        isReplacing = false
        next()
    }
}

struct StrapStep: View {
    @Binding var newKey: AuthKey?
    let enterKey: () -> Void
    let next: () -> Void
    @Environment(StrapModel.self) private var strap
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Stays true when the link breaks later: the key is right.
    @State private var isAccepted = false
    @State private var isTrying = false

    var body: some View {
        StepScreen(title: localized(.Setup.strapTitle)) {
            if isAccepted {
                EmptyState(title: localized(.Setup.strapConnected), message: details, symbol: "checkmark.circle")
            } else {
                if let problem = strap.problem {
                    StrapProblemView(problem: problem, enterKey: enterKey)
                } else {
                    Text(localized(.Setup.strapPermission)).lead()
                }
                RowsCard {
                    Group {
                        FactRow(localized(.Setup.strapWear), symbol: "checkmark.circle")
                        FactRow(localized(.Setup.strapCloseZepp), symbol: "xmark.app")
                        FactRow(localized(.Setup.strapBluetooth), symbol: "antenna.radiowaves.left.and.right")
                    }
                    .padding(.vertical, DS.Spacing.m)
                }
            }
        } actions: {
            if isAccepted {
                Button(localized(.Setup.next), action: next).buttonStyle(PrimaryButtonStyle(isWide: true))
            } else if strap.problem != .wrongKey {
                Button(action: connect) {
                    if isTrying {
                        BusyLabel(strap.activity ?? localized(.Setup.strapSearching))
                    } else {
                        Text(localized(strap.problem == nil ? .Setup.strapConnect : .Common.actionRetry))
                    }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(isTrying)
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.change, value: strap.problem)
        .animation(reduceMotion ? nil : DS.Motion.change, value: isAccepted)
        .sensoryFeedback(.success, trigger: isAccepted) { _, new in new }
        .onChange(of: strap.isConnected, initial: true) { _, isConnected in
            // A new key that was not tried yet must not pass on the connection of the old one.
            if isConnected, newKey == nil { isAccepted = true }
        }
        .onChange(of: strap.problem) { _, problem in if problem != nil { isTrying = false } }
        #if DEBUG
            .task {
                if StrapRehearsal.Scenario.fromLaunch != nil, SetupStep.fromLaunch == .strap { connect() }
            }
        #endif
    }

    private var details: String {
        guard let level = strap.reading?.batteryLevel else { return localized(.Setup.strapAccepted) }
        return localized(.Setup.strapAcceptedBattery(level: level))
    }

    private func connect() {
        isTrying = true
        let key = newKey
        newKey = nil
        Task {
            if let key {
                await strap.setKey(key)
                // Nothing was saved, so it has to stay for another try.
                if strap.problem == .keychain { newKey = key }
            } else {
                await strap.sync()
            }
            if strap.problem != nil { isTrying = false }
        }
    }
}

struct ProfileStep: View {
    let next: () -> Void
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @State private var draft = ProfileDraft()
    @FocusState private var focus: ProfileDraft.Field?
    @State private var isSaving = false
    @State private var hasFailed = false

    var body: some View {
        ProfileForm(draft: $draft, focus: $focus)
            .navigationTitle(localized(.Setup.profileTitle))
            // The strap has accepted the key; there is nothing to go back to.
            .navigationBarBackButtonHidden()
            .bottomActions {
                if focus != nil {
                    EndTypingButton { focus = nil }
                } else {
                    Button(localized(.Setup.next), action: save)
                        .buttonStyle(PrimaryButtonStyle(isWide: true))
                        .disabled(draft.profile == nil || isSaving)
                }
            }
            .alert(localized(.Setup.profileFailedTitle), isPresented: $hasFailed) {
                Button("OK") {}
            } message: {
                Text(localized(.Setup.profileFailedMessage))
            }
    }

    private func save() {
        guard let profile = draft.profile else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await strap.save(profile)
                next()
            } catch {
                hasFailed = true
            }
        }
    }
}

struct FirstSyncStep: View {
    let enterKey: () -> Void
    let finish: () -> Void
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var nights: Int?

    private var isDone: Bool { strap.lastSync != nil && !strap.isSyncing }

    var body: some View {
        StepScreen(title: isDone ? localized(.Setup.syncDoneTitle) : localized(.Setup.syncTitle)) {
            if isDone {
                summary
            } else if let problem = strap.problem {
                StrapProblemView(problem: problem, enterKey: enterKey)
                Text(localized(.Setup.syncPartial)).lead()
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text("\(Int(strap.progress * 100))%")
                        .font(DS.Typography.valueLarge)
                        .foregroundStyle(DS.Palette.text)
                        .contentTransition(.numericText())
                    Text(strap.activity ?? localized(.Setup.strapSearching))
                        .font(DS.Typography.headline)
                        .foregroundStyle(DS.Palette.text)
                    ProgressView(value: strap.progress)
                        .tint(DS.Palette.text.color)
                        .padding(.top, DS.Spacing.s)
                        .accessibilityHidden(true)
                }
                .cardSurface()
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
                Text(localized(.Setup.syncWait))
                    .lead()
            }
        } actions: {
            if isDone {
                Button(localized(.Setup.syncSeeData), action: finish).buttonStyle(PrimaryButtonStyle(isWide: true))
            } else {
                if let problem = strap.problem, problem != .wrongKey {
                    Button(localized(.Common.actionRetry)) { Task { await strap.sync() } }
                        .buttonStyle(PrimaryButtonStyle(isWide: true))
                }
                Button(localized(.Setup.syncOpenApp), action: finish).buttonStyle(SecondaryButtonStyle(isWide: true))
            }
        }
        .navigationBarBackButtonHidden()
        .animation(reduceMotion ? nil : DS.Motion.change, value: strap.problem)
        .animation(reduceMotion ? nil : DS.Motion.change, value: isDone)
        .sensoryFeedback(.success, trigger: isDone) { _, new in new }
        // The sync began with the connection, unless the strap went away meanwhile.
        .task { if !isDone, !strap.isSyncing, strap.problem == nil { await strap.sync() } }
        .task(id: strap.dataVersion) { nights = await data?.nightCount(days: 60) }
    }

    @ViewBuilder private var summary: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            SymbolLabel(title: nightsTitle, symbol: "checkmark.circle.fill", tint: DS.Palette.text)
            Text(nightsNote).lead()
        }
        .cardSurface()
        FactRow(localized(.Setup.syncDaily(retention: SyncReminder.retention)), symbol: "clock").cardSurface()
    }

    private var nightsTitle: String {
        guard let nights, nights > 0 else { return localized(.Setup.syncInPhone) }
        return localized(.Setup.syncNights(count: nights))
    }

    private var nightsNote: String {
        (nights ?? 0) >= 7
            ? localized(.Setup.syncEnough) : localized(.Setup.syncNotEnough)
    }
}
