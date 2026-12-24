import HelioLanguage
import HelioStore
import SwiftUI

/// Where, when and with whom the user trains. Only the user adds places and hours; trainings there and then get their
/// kind by themselves.
struct PlacesScreen: View {
    /// Opens the form of a new place at once.
    var startsAdding = false

    private struct Editing: Identifiable {
        let place: WorkoutPlace?
        var id: UUID? { place?.id }
    }

    private struct EditingHours: Identifiable {
        let rule: HourRule?
        var id: UUID? { rule?.id }
    }

    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var model: PlacesModel?
    @State private var editing: Editing?
    @State private var editingHours: EditingHours?
    @State private var needsSettings = false
    @State private var hasDeleteFailed = false

    var body: some View {
        List {
            Group {
                if let model {
                    if let places = model.places {
                        list(places, model)
                        if !places.isEmpty {
                            access(model)
                        } else if let trouble = model.trouble {
                            // Before the first place too: it explains why "Jestem tutaj" cannot work.
                            Section {
                                settings(trouble)
                            } header: {
                                Text(localized(.Places.location))
                            }
                        }
                        hours(model)
                        partner(model)
                    } else if model.hasFailed {
                        EmptyState(
                            title: localized(.Places.failedTitle), message: localized(.Places.failedMessage),
                            symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry),
                            action: { Task { await model.load() } }
                        )
                        .listRowInsets(EdgeInsets())
                    }
                }
            }
            .groupedRow()
        }
        .groupedStyle()
        .animation(reduceMotion ? nil : DS.Motion.change, value: model?.places)
        .animation(reduceMotion ? nil : DS.Motion.change, value: model?.isLookingUp)
        .animation(reduceMotion ? nil : DS.Motion.change, value: model?.hours)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(localized(.Places.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(localized(.Places.add), systemImage: "plus") { editing = Editing(place: nil) }
                .disabled(model?.places == nil)
        }
        .sheet(item: $editing) { editing in
            if let model { PlaceEditor(model: model, place: editing.place) }
        }
        .sheet(item: $editingHours) { editing in
            if let model { HourRuleEditor(model: model, rule: editing.rule) }
        }
        .alert(localized(.Places.deleteFailed), isPresented: $hasDeleteFailed) {
            Button("OK") {}
        } message: {
            Text(localized(.Places.storageMessage))
        }
        .task {
            guard model == nil, let data else { return }
            let model = PlacesModel.model(for: data)
            self.model = model
            if startsAdding { editing = Editing(place: nil) }
            await model.start()
            #if DEBUG
                // `-miejsce nowe` and `-godziny nowe` open the forms (screenshots).
                if UserDefaults.standard.string(forKey: "godziny") == "nowe" { editingHours = .init(rule: nil) }
                if UserDefaults.standard.string(forKey: "miejsce") == "nowe" { editing = Editing(place: nil) }
            #endif
        }
        // The list of trainings shows the new kinds.
        .onChange(of: model?.labelVersion) { old, _ in if old != nil { Task { await strap.refresh() } } }
    }

    // MARK: - Places

    @ViewBuilder private func list(_ places: [WorkoutPlace], _ model: PlacesModel) -> some View {
        Section {
            if places.isEmpty {
                EmptyState(
                    title: localized(.Places.emptyTitle),
                    message: localized(.Places.emptyMessage),
                    symbol: "mappin.and.ellipse", actionTitle: localized(.Places.add),
                    action: { editing = Editing(place: nil) }, tint: DS.Palette.groupPlaces
                )
                .listRowInsets(EdgeInsets())
            }
            ForEach(places) { place in
                Button {
                    editing = Editing(place: place)
                } label: {
                    PlaceRow(place: place, isLookingUp: model.isLookingUp)
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint(localized(.Places.editHint))
                .swipeActions(allowsFullSwipe: false) {
                    Button(localized(.Places.delete), role: .destructive) {
                        Task { hasDeleteFailed = await !model.delete(place) }
                    }
                }
            }
        } header: {
            if !places.isEmpty { Text(localized(.Places.places)) }
        } footer: {
            Text(localized(.Places.privacy)).footnote()
        }
    }

    // MARK: - Hours and partner

    private func hours(_ model: PlacesModel) -> some View {
        Section {
            ForEach(model.hours) { rule in
                Button {
                    editingHours = EditingHours(rule: rule)
                } label: {
                    HourRuleRow(rule: rule)
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint(localized(.Places.hoursEditHint))
                .swipeActions(allowsFullSwipe: false) {
                    Button(localized(.Places.delete), role: .destructive) {
                        Task { hasDeleteFailed = await !model.delete(rule) }
                    }
                }
            }
            Button {
                editingHours = EditingHours(rule: nil)
            } label: {
                SettingRow(localized(.Places.hoursAdd), symbol: "clock.fill", tint: DS.Palette.groupPlaces)
            }
            .buttonStyle(PressableStyle())
        } header: {
            Text(localized(.Places.hours))
        } footer: {
            Text(hoursNote(model)).footnote()
        }
    }

    private func hoursNote(_ model: PlacesModel) -> String {
        let day = Date.FormatStyle(locale: Wording.locale).day().month(.wide).year()
        return model.hoursEnd.map { localized(.Places.hoursNoteBefore(date: $0.formatted(day))) }
            ?? localized(.Places.hoursNote)
    }

    private func partner(_ model: PlacesModel) -> some View {
        Section {
            PartnerField(model: model)
        } header: {
            Text(localized(.Places.partner))
        } footer: {
            Text(localized(.Places.partnerNote)).footnote()
        }
    }

    // MARK: - Permission

    @ViewBuilder private func access(_ model: PlacesModel) -> some View {
        switch model.location.access {
        case .notAsked:
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.l) {
                    Text(localized(.Places.permissionText)).lead()
                    Button(localized(.Places.permissionAllow)) { model.location.askWhenInUse() }
                        .buttonStyle(PrimaryButtonStyle(isWide: true))
                }
                .padding(.vertical, DS.Spacing.s)
            } header: {
                Text(localized(.Places.location))
            }
        case .denied:
            Section {
                if let trouble = model.trouble { settings(trouble) }
            } header: {
                Text(localized(.Places.location))
            }
        case .whenInUse, .always:
            Section {
                if let trouble = model.trouble { settings(trouble) }
                SettingRow(
                    localized(.Places.phoneWorkouts), symbol: "iphone", tint: DS.Palette.groupPlaces,
                    value: localized(.Places.enabled))
                Toggle(isOn: visits(model)) {
                    SettingRow(
                        localized(.Places.strapWorkouts), symbol: "applewatch.side.right", tint: DS.Palette.groupPlaces)
                }
                .tint(DS.Palette.groupPlaces.color)
                .alert(localized(.Places.alwaysTitle), isPresented: $needsSettings) {
                    Button(localized(.Places.settingsOpen), action: openSettings)
                    Button(localized(.Common.actionCancel), role: .cancel) {}
                } message: {
                    Text(localized(.Places.alwaysMessage))
                }
            } header: {
                Text(localized(.Places.location))
            } footer: {
                Text(localized(.Places.locationNote)).footnote()
            }
        }
    }

    private func settings(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            FactRow(text, symbol: "location.slash", tint: DS.Palette.stateAttention)
            Button(localized(.Places.settingsOpen), action: openSettings).buttonStyle(SecondaryButtonStyle())
        }
        .padding(.vertical, DS.Spacing.s)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func visits(_ model: PlacesModel) -> Binding<Bool> {
        Binding {
            model.isWatchingVisits
        } set: { isOn in
            needsSettings = !model.setVisits(isOn)
        }
    }
}

private struct PlaceRow: View {
    let place: WorkoutPlace
    let isLookingUp: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
        layout {
            KindEmblem(kind: place.kind)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(place.title).font(DS.Typography.row).foregroundStyle(DS.Palette.text)
                Text(place.subtitle).font(DS.Typography.label).foregroundStyle(DS.Palette.textSecondary)
                if isLookingUp, place.lookup == .waitingForPoint || place.lookup == .waitingForAddress {
                    BusyLabel(localized(.Places.looking)).font(DS.Typography.label).foregroundStyle(
                        DS.Palette.textSecondary)
                } else if let status = place.status {
                    Label {
                        Text(status.text)
                    } icon: {
                        Image(systemName: status.symbol).foregroundStyle(DS.Palette.stateAttention)
                    }
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Palette.text)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Spacing.xs)
        // The same under every row, also under the text of a status.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

extension PlacesModel {
    /// What only Settings can change. Nil when nothing is in the way, or when nobody was asked yet.
    var trouble: String? {
        switch location.access {
        case .notAsked: nil
        case .denied: localized(.Places.troubleDenied)
        case .whenInUse, .always:
            location.isPrecise
                ? nil : localized(.Places.troubleImprecise)
        }
    }
}

extension WorkoutPlace {
    var title: String { ownName ?? localized(.Places.point) }

    /// Nil when it has neither a name nor an address yet.
    var ownName: String? { name.isEmpty ? address : name }

    /// Kind and address, without repeating the title.
    var subtitle: String {
        let detail = name.isEmpty ? nil : address ?? localized(.Places.pointDetail)
        return [kind.title, detail].compactMap(\.self).joined(separator: ", ")
    }

    /// What it still waits for. Nil when it is ready.
    var status: (text: String, symbol: String)? {
        switch lookup {
        case .done: nil
        case .waitingForPoint: (localized(.Places.statusWaitingPoint), "wifi.slash")
        case .waitingForAddress: (localized(.Places.statusWaitingAddress), "wifi.slash")
        case .addressNotFound:
            (localized(.Places.statusNotFound), "exclamationmark.triangle")
        }
    }
}
