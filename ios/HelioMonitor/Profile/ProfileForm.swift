import HelioLanguage
import HelioStore
import SwiftUI

/// Fields of the profile, for the setup and the "Opaska" tab.
struct ProfileForm: View {
    @Binding var draft: ProfileDraft
    /// The screen around it has the button that ends typing, because number pads have none.
    let focus: FocusState<ProfileDraft.Field?>.Binding

    var body: some View {
        Form {
            Group {
                Section {
                    row(localized(.Profile.birthYear), "calendar", DS.Palette.groupProfile, .birthYear, unit: nil)
                    Picker(selection: $draft.sex) {
                        Text(localized(.Profile.notGiven)).tag(UserProfile.Sex?.none)
                        Text(localized(.Profile.female)).tag(UserProfile.Sex?.some(.female))
                        Text(localized(.Profile.male)).tag(UserProfile.Sex?.some(.male))
                    } label: {
                        SettingRow(localized(.Profile.sex), symbol: "person.fill", tint: DS.Palette.groupProfile)
                    }
                    .font(DS.Typography.body)
                    .tint(DS.Palette.textSecondary.color)
                } footer: {
                    Text(localized(.Profile.footerAge)).footnote()
                }
                Section {
                    row(
                        localized(.Profile.maximumHeartRate), "heart.fill", DS.Palette.heartRate, .maximumHeartRate,
                        unit: localized(.Common.unitBeatsPerMinute))
                } footer: {
                    Text(localized(.Profile.footerMaximumHeartRate)).footnote()
                }
                Section {
                    row(localized(.Profile.height), "ruler.fill", DS.Palette.groupProfile, .height, unit: "cm")
                    row(localized(.Profile.weight), "scalemass.fill", DS.Palette.groupProfile, .weight, unit: "kg")
                } footer: {
                    Text(localized(.Profile.footerBody)).footnote()
                }
            }
            .groupedRow()
        }
        .groupedStyle()
        .scrollDismissesKeyboard(.interactively)
    }

    private func row(
        _ title: String, _ symbol: String, _ tint: ColorToken, _ field: ProfileDraft.Field, unit: String?
    ) -> some View {
        ProfileRow(
            symbol: symbol, tint: tint, title: title, unit: unit, text: $draft[field],
            error: focus.wrappedValue == field ? nil : draft.error(in: field),
            startTyping: { focus.wrappedValue = field }
        )
        .keyboardType(field == .weight || field == .height ? .decimalPad : .numberPad)
        .focused(focus, equals: field)
    }
}

private struct ProfileRow: View {
    let symbol: String
    let tint: ColorToken
    let title: String
    let unit: String?
    @Binding var text: String
    let error: String?
    let startTyping: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            let isStacked = typeSize.isAccessibilitySize
            let layout =
                isStacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.xs))
                : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
            layout {
                SymbolTile(symbol: symbol, tint: tint)
                Text(title).foregroundStyle(DS.Palette.text).layoutPriority(1).accessibilityHidden(true)
                HStack(spacing: DS.Spacing.xs) {
                    TextField(
                        title, text: $text,
                        prompt: Text(localized(.Profile.notGiven)).foregroundStyle(DS.Palette.textSecondary)
                    )
                    .multilineTextAlignment(isStacked ? .leading : .trailing)
                    .foregroundStyle(DS.Palette.text)
                    .accessibilityLabel(unit.map { "\(title), \($0)" } ?? title)
                    if let unit, !text.isEmpty {
                        Text(unit).foregroundStyle(DS.Palette.textSecondary).accessibilityHidden(true)
                    }
                }
            }
            .font(DS.Typography.body)
            .frame(minHeight: DS.Size.touch)
            // The field alone is only as high as its text; a tap anywhere in the row starts typing.
            .contentShape(.rect)
            .onTapGesture(perform: startTyping)
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Palette.text)
                    .padding(.bottom, DS.Spacing.s)
            }
        }
        .listRowInsets(.vertical, DS.Spacing.xs)
        // Not under the text of the error.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

/// Stands in for the main action while a number pad is open. Next to it on the keyboard, it would cover it.
struct EndTypingButton: View {
    let action: () -> Void

    var body: some View {
        Button(localized(.Profile.done), action: action).buttonStyle(PrimaryButtonStyle(isWide: true))
    }
}

/// The profile opened from the "Opaska" tab.
struct ProfileScreen: View {
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ProfileDraft?
    @FocusState private var focus: ProfileDraft.Field?
    @State private var isSaving = false
    @State private var hasLoadFailed = false
    @State private var hasSaveFailed = false

    var body: some View {
        Group {
            if let draft {
                ProfileForm(
                    draft: Binding {
                        draft
                    } set: {
                        self.draft = $0
                    }, focus: $focus)
            } else if hasLoadFailed {
                ScrollView {
                    EmptyState(
                        title: localized(.Profile.loadFailedTitle), message: localized(.Profile.loadFailedMessage),
                        symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry),
                        action: { Task { await load() } }
                    )
                    .padding(DS.Spacing.screen)
                }
            } else {
                Color.clear
            }
        }
        .background(DS.Palette.background)
        .navigationTitle(localized(.Profile.title))
        .navigationBarTitleDisplayMode(.inline)
        .bottomActions {
            if focus != nil {
                EndTypingButton { focus = nil }
            } else {
                Button(action: save) {
                    if isSaving { BusyLabel(localized(.Profile.saving)) } else { Text(localized(.Profile.save)) }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(draft?.profile == nil || isSaving)
            }
        }
        .alert(localized(.Profile.saveFailedTitle), isPresented: $hasSaveFailed) {
            Button("OK") {}
        } message: {
            Text(localized(.Profile.saveFailedMessage))
        }
        .task { await load() }
    }

    private func load() async {
        guard let data, draft == nil else { return }
        do {
            draft = ProfileDraft(try await data.database.profile(), now: data.now)
        } catch {
            hasLoadFailed = true
        }
    }

    private func save() {
        guard let profile = draft?.profile else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await strap.save(profile)
                dismiss()
            } catch {
                hasSaveFailed = true
            }
        }
    }
}
