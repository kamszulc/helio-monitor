import HelioLanguage
import HelioStore
import SwiftUI
import UIKit

/// The "Opaska" tab: the strap, its battery and data at the top, and everything about the strap and the user.
struct StrapScreen: View {
    /// Nil on sample data, which has no key and nothing to erase.
    var actions: AppActions?

    enum Destination: Hashable {
        case key, profile, log, about, alarms, places, zeppImport
        case license(License)
    }

    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var path: [Destination] = []
    @State private var isReminderOn = false
    @State private var isReminderRefused = false
    @State private var isAskingToErase = false
    @State private var hasEraseFailed = false
    @State private var stored: StoredData?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Group {
                    problem
                    header
                    if let stored { StoredDataSection(stored: stored) }
                    settings
                    firmware
                    if actions != nil { release }
                }
                .groupedRow()
            }
            .groupedStyle()
            .animation(reduceMotion ? nil : DS.Motion.change, value: strap.isSyncing)
            .animation(reduceMotion ? nil : DS.Motion.change, value: strap.problem)
            .navigationTitle(localized(.Common.tabStrap))
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .alarms: AlarmsScreen()
                case .places: PlacesScreen()
                case .zeppImport: ImportScreen()
                case .key: ReplaceKeyScreen()
                case .profile: ProfileScreen()
                case .log: ConnectionLogScreen()
                case .about: AboutScreen()
                case .license(let license): LicenseScreen(license: license)
                }
            }
        }
        .task { isReminderOn = actions?.reminder.isEnabled ?? false }
        .task(id: strap.dataVersion) {
            guard let data else { return }
            // What is shown stays when the database cannot be read.
            do {
                let loaded = try await StoredData.load(from: data)
                if !Task.isCancelled { stored = loaded }
            } catch {}
        }
        #if DEBUG
            // `-ekran klucz|profil|dziennik|aplikacja|alarmy|miejsca|import` opens a screen directly (screenshots).
            .onAppear {
                let screens: [String: Destination] = [
                    "klucz": .key, "profil": .profile, "dziennik": .log, "aplikacja": .about,
                    "alarmy": .alarms, "miejsca": .places, "import": .zeppImport,
                ]
                if let screen = screens[UserDefaults.standard.string(forKey: "ekran") ?? ""] { path = [screen] }
            }
        #endif
    }

    // MARK: - Sync

    @ViewBuilder private var problem: some View {
        if let problem = strap.problem {
            Section {
                StrapProblemView(problem: problem, enterKey: { path = [.key] })
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private var header: some View {
        Section {
            StrapHeader()
        }
    }

    private var now: Date { data?.now ?? .now }

    private var firmware: some View {
        Section {
            SettingRow(
                "Firmware", symbol: "cpu", tint: DS.Palette.groupPlain,
                value: strap.reading?.firmware
                    ?? (strap.isAwaitingReading ? localized(.Strap.reading) : localized(.Common.noData)))
        } footer: {
            if let reading = strap.reading {
                Text(localized(.Strap.firmwareRead(moment: Wording.moment(reading.date, now: now)))).footnote()
            }
        }
    }

    // MARK: - Settings

    private var settings: some View {
        Section {
            link(.alarms, localized(.Strap.alarms), "alarm.fill", DS.Palette.groupAlarms)
            link(.places, localized(.Strap.settingsWorkouts), "mappin.and.ellipse", DS.Palette.groupPlaces)
            link(.zeppImport, localized(.Strap.import), "square.and.arrow.down.fill", DS.Palette.groupImport)
            link(.profile, localized(.Strap.profile), "person.fill", DS.Palette.groupProfile)
            if let actions {
                link(
                    .key, localized(.Strap.key), "key.fill", DS.Palette.groupKey,
                    value: strap.hasKey ? localized(.Strap.keySaved) : localized(.Strap.keyMissing))
                Toggle(isOn: reminder(actions)) {
                    SettingRow(
                        localized(.Strap.reminderToggle), symbol: "bell.fill",
                        tint: DS.Palette.groupReminder)
                }
                .tint(DS.Palette.groupReminder.color)
                .alert(localized(.Strap.reminderOffTitle), isPresented: $isReminderRefused) {
                    Button(localized(.Strap.problemOpenSettings)) {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                    Button(localized(.Common.actionCancel), role: .cancel) {}
                } message: {
                    Text(localized(.Strap.reminderOffMessage))
                }
            }
            link(.log, localized(.Strap.logTitle), "text.alignleft", DS.Palette.groupLog)
            if let actions {
                Button(action: actions.showDemo) {
                    SettingRow(localized(.Strap.demoShow), symbol: "theatermasks.fill", tint: DS.Palette.groupDemo)
                }
            }
            link(.about, localized(.Strap.about), "info.circle", DS.Palette.groupPlain)
        } footer: {
            if actions == nil {
                Text(localized(.Strap.demoFooter)).footnote()
            }
        }
    }

    private func link(
        _ destination: Destination, _ title: String, _ symbol: String, _ tint: ColorToken, value: String? = nil
    ) -> some View {
        NavigationLink(value: destination) { SettingRow(title, symbol: symbol, tint: tint, value: value) }
    }

    private func reminder(_ actions: AppActions) -> Binding<Bool> {
        Binding {
            isReminderOn
        } set: { isOn in
            isReminderOn = isOn
            guard isOn else { return actions.reminder.disable() }
            Task {
                isReminderOn = (try? await actions.enableReminder()) ?? false
                isReminderRefused = !isReminderOn
            }
        }
    }

    private var release: some View {
        Section {
            Button {
                Task { await strap.disconnect() }
            } label: {
                SettingRow(localized(.Strap.disconnect), symbol: "xmark", tint: DS.Palette.groupPlain)
            }
            .disabled(!strap.hasKey || strap.connectionTitle == localized(.Strap.disconnected))
            Button(role: .destructive) {
                isAskingToErase = true
            } label: {
                SettingRow(
                    localized(.Strap.erase), symbol: "trash.fill", tint: DS.Palette.destructive,
                    titleTint: DS.Palette.destructive)
            }
            .alert(localized(.Strap.eraseTitle), isPresented: $isAskingToErase) {
                Button(localized(.Strap.eraseKeepKey), role: .destructive) { erase(includingKey: false) }
                Button(localized(.Strap.eraseAll), role: .destructive) { erase(includingKey: true) }
                Button(localized(.Common.actionCancel), role: .cancel) {}
            } message: {
                Text(localized(.Strap.eraseMessage))
            }
            .alert(localized(.Strap.eraseFailedTitle), isPresented: $hasEraseFailed) {
                Button("OK") {}
            } message: {
                Text(localized(.Strap.eraseFailedMessage))
            }
        } footer: {
            Text(localized(.Strap.releaseFooter))
                .footnote()
        }
    }

    private func erase(includingKey: Bool) {
        Task {
            do {
                try await strap.erase(includingKey: includingKey)
                actions?.reminder.disable()
                await actions?.erased()
            } catch {
                hasEraseFailed = true
            }
        }
    }
}
