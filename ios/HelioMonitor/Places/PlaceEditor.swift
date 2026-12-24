import HelioLanguage
import HelioProtocol
import HelioStore
import SwiftUI

/// What the form of a place holds. An address and a point from GPS replace each other.
struct PlaceDraft: Equatable {
    static let radii = [50, 100, 150, 200, 300, 500]

    private let id: UUID
    var name: String
    var kind: WorkoutKind?
    var radius: Int
    /// The same as in `original` until the user types another one.
    var address: String {
        didSet { if address != oldValue { point = address == original?.address ? original?.coordinate : nil } }
    }
    private(set) var point: Coordinate?
    /// Of a point read in this form.
    private(set) var accuracy: Double?
    private let original: WorkoutPlace?

    init(_ place: WorkoutPlace? = nil) {
        original = place
        id = place?.id ?? UUID()
        name = place?.name ?? ""
        kind = place?.kind
        radius = Int(place?.radius ?? WorkoutPlace.defaultRadius)
        address = place?.address ?? ""
        point = place?.coordinate
    }

    mutating func use(_ point: Coordinate, accuracy: Double) {
        address = ""
        self.point = point
        self.accuracy = accuracy
    }

    /// Nil until there is a kind and either an address or a point.
    var place: WorkoutPlace? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let kind, point != nil || !address.isEmpty else { return nil }
        let isSamePoint = original != nil && point == original?.coordinate && address == original?.address ?? ""
        return WorkoutPlace(
            id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, radius: Double(radius),
            address: address.isEmpty ? nil : address, coordinate: point,
            isNotFound: isSamePoint ? original?.isNotFound ?? false : false)
    }

    var isChanged: Bool { place != original }
}

/// The form of a new or an existing place.
struct PlaceEditor: View {
    let model: PlacesModel
    let original: WorkoutPlace?
    @State private var draft: PlaceDraft
    @State private var isReading = false
    @State private var isSaving = false
    @State private var trouble: PlacesModel.Position?
    @State private var hasFailed = false
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: PlacesModel, place: WorkoutPlace?) {
        self.model = model
        original = place
        _draft = State(initialValue: PlaceDraft(place))
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    whereabouts
                    Section {
                        Picker(selection: $draft.kind) {
                            if draft.kind == nil { Text(localized(.Places.choose)).tag(WorkoutKind?.none) }
                            ForEach(WorkoutKind.allCases, id: \.self) { kind in
                                Label(kind.title, systemImage: kind.symbol).tag(WorkoutKind?.some(kind))
                            }
                        } label: {
                            Text(localized(.Places.kind)).foregroundStyle(DS.Palette.text)
                        }
                        SingleLineField(
                            localized(.Places.name), text: $draft.name, prompt: localized(.Places.namePrompt),
                            isTyping: $isTyping)
                    }
                    Section {
                        Picker(selection: $draft.radius) {
                            ForEach(PlaceDraft.radii, id: \.self) { Text("\($0) m").tag($0) }
                        } label: {
                            Text(localized(.Places.radius)).foregroundStyle(DS.Palette.text)
                        }
                    } footer: {
                        Text(localized(.Places.radiusNote)).footnote()
                    }
                    if let original { delete(original) }
                }
                .font(DS.Typography.body)
                .tint(DS.Palette.textSecondary.color)
                .groupedRow()
                .disabled(isSaving)
            }
            .groupedStyle()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(original == nil ? localized(.Places.new) : localized(.Places.edit))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized(.Common.actionCancel), role: .cancel) { dismiss() }.disabled(isSaving)
                }
            }
            .bottomActions {
                Button(localized(.Places.save)) {
                    if let place = draft.place { apply { await model.save(place) } }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(draft.place == nil || !draft.isChanged || isSaving || isReading)
            }
            .alert(localized(.Places.saveFailed), isPresented: $hasFailed) {
                Button("OK") {}
            } message: {
                Text(localized(.Places.storageMessage))
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func apply(_ work: @escaping () async -> Bool) {
        isSaving = true
        Task {
            if await work() { dismiss() } else { hasFailed = true }
            isSaving = false
        }
    }

    // MARK: - Where

    private var whereabouts: some View {
        Section {
            SingleLineField(
                localized(.Places.address), text: $draft.address, prompt: localized(.Places.addressPrompt),
                isTyping: $isTyping
            )
            .textContentType(.fullStreetAddress)
            Button(action: read) {
                if isReading {
                    BusyLabel(localized(.Places.hereBusy))
                } else {
                    Label(localized(.Places.here), systemImage: "location.fill")
                }
            }
            .foregroundStyle(DS.Palette.text)
            .disabled(isReading)
            if let trouble { PositionProblem(trouble) }
        } footer: {
            Text(note).footnote()
        }
    }

    private var note: String {
        if let accuracy = draft.accuracy, draft.point != nil, draft.address.isEmpty {
            return localized(.Places.noteAccuracy(metres: Int(accuracy.rounded(.up))))
        }
        if draft.point != nil, draft.address.isEmpty { return localized(.Places.notePoint) }
        return localized(.Places.noteAddress)
    }

    private func read() {
        isTyping = false
        trouble = nil
        isReading = true
        Task {
            defer { isReading = false }
            let position = await model.here()
            if case .found(let point, let accuracy) = position {
                draft.use(point, accuracy: accuracy)
            } else {
                trouble = position
            }
        }
    }

    private func delete(_ place: WorkoutPlace) -> some View {
        Section {
            Button(role: .destructive) {
                apply { await model.delete(place) }
            } label: {
                ValueRow(localized(.Places.remove))
            }
        } footer: {
            Text(localized(.Places.removeNote)).footnote()
        }
    }
}

/// Why there is no position, and the way to Settings when that helps.
struct PositionProblem: View {
    let position: PlacesModel.Position
    @Environment(\.openURL) private var openURL

    init(_ position: PlacesModel.Position) { self.position = position }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            FactRow(text, symbol: "exclamationmark.triangle")
            if position != .unknown {
                Button(localized(.Places.settingsOpen)) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.vertical, DS.Spacing.xs)
    }

    private var text: String {
        switch position {
        case .denied: localized(.Places.positionDenied)
        case .imprecise: localized(.Places.positionImprecise)
        case .unknown, .found: localized(.Places.positionUnknown)
        }
    }
}
