import HelioLanguage
import HelioProtocol
import HelioStore
import SwiftUI

/// What the form of usual hours holds.
struct HourRuleDraft: Equatable {
    private let original: HourRule?
    private let id: UUID
    var start: Int
    var end: Int
    var kind: WorkoutKind?
    var name: String

    init(_ rule: HourRule? = nil) {
        original = rule
        id = rule?.id ?? UUID()
        start = rule?.start ?? 12 * 60
        end = rule?.end ?? 13 * 60
        kind = rule?.kind
        name = rule?.name ?? ""
    }

    /// Nil until there is a kind and some time.
    var rule: HourRule? {
        guard let kind, start != end else { return nil }
        return HourRule(
            id: id, start: start, end: end, kind: kind, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var isChanged: Bool { rule != original }
}

/// The form of new or existing hours.
struct HourRuleEditor: View {
    let model: PlacesModel
    let original: HourRule?
    @State private var draft: HourRuleDraft
    @State private var isSaving = false
    @State private var hasFailed = false
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: PlacesModel, rule: HourRule?) {
        self.model = model
        original = rule
        _draft = State(initialValue: HourRuleDraft(rule))
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        TimeOfDayPicker(localized(.Places.hoursFrom), minute: $draft.start)
                        TimeOfDayPicker(localized(.Places.hoursTo), minute: $draft.end)
                    } footer: {
                        Text(note).footnote()
                    }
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
                            localized(.Places.hoursPlace), text: $draft.name,
                            prompt: localized(.Places.hoursPlacePrompt),
                            isTyping: $isTyping)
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
            .navigationTitle(original == nil ? localized(.Places.hoursNew) : localized(.Places.hoursChange))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized(.Common.actionCancel), role: .cancel) { dismiss() }.disabled(isSaving)
                }
            }
            .bottomActions {
                Button(localized(.Places.save)) {
                    if let rule = draft.rule { apply { await model.save(rule) } }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(draft.rule == nil || !draft.isChanged || isSaving)
            }
            .alert(localized(.Places.hoursFailed), isPresented: $hasFailed) {
                Button("OK") {}
            } message: {
                Text(localized(.Places.storageMessage))
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private var note: String {
        if draft.start == draft.end { return localized(.Places.hoursInvalid) }
        return draft.start > draft.end ? localized(.Places.hoursOvernight) : localized(.Places.hoursLimits)
    }

    private func apply(_ work: @escaping () async -> Bool) {
        isSaving = true
        Task {
            if await work() { dismiss() } else { hasFailed = true }
            isSaving = false
        }
    }

    private func delete(_ rule: HourRule) -> some View {
        Section {
            Button(role: .destructive) {
                apply { await model.delete(rule) }
            } label: {
                ValueRow(localized(.Places.hoursRemove))
            }
        } footer: {
            Text(localized(.Places.hoursRemoveNote)).footnote()
        }
    }
}

struct HourRuleRow: View {
    let rule: HourRule
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
        layout {
            KindEmblem(kind: rule.kind)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(rule.hours).font(DS.Typography.row).foregroundStyle(DS.Palette.text)
                Text(rule.subtitle).font(DS.Typography.label).foregroundStyle(DS.Palette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Spacing.xs)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Wording.spoken(rule.hours)), \(rule.subtitle)")
    }
}

extension HourRule {
    /// "13:30–15:15".
    var hours: String {
        [start, end].map { Wording.time(secondOfDay: $0 * 60) }.joined(separator: "–")
    }

    /// Kind and place.
    var subtitle: String { name.isEmpty ? kind.title : "\(kind.title), \(name)" }
}

/// The name of the partner, saved when typing ends.
struct PartnerField: View {
    /// Characters. More would not fit on the buttons.
    static let longest = 24

    let model: PlacesModel
    @State private var name: String
    @State private var hasFailed = false
    @FocusState private var isTyping: Bool

    init(model: PlacesModel) {
        self.model = model
        _name = State(initialValue: model.partner ?? "")
    }

    var body: some View {
        SingleLineField(
            localized(.Places.partnerField), text: $name, prompt: localized(.Places.partnerPrompt), isTyping: $isTyping
        )
        .textContentType(.givenName)
        .autocorrectionDisabled()
        .onChange(of: name) { _, new in if new.count > Self.longest { name = String(new.prefix(Self.longest)) } }
        .onChange(of: isTyping) { _, isTyping in if !isTyping { save() } }
        // Going back does not always end typing first.
        .onDisappear(perform: save)
        .alert(localized(.Places.partnerFailed), isPresented: $hasFailed) {
            Button("OK") {}
        } message: {
            Text(localized(.Places.storageMessage))
        }
    }

    private func save() {
        Task { hasFailed = await !model.setPartner(name) }
    }
}
