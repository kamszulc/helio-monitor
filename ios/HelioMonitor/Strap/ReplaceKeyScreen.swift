import HelioLanguage
import SwiftUI

/// Another key in place of the stored one.
struct ReplaceKeyScreen: View {
    @Environment(StrapModel.self) private var strap
    @Environment(\.dismiss) private var dismiss
    @State private var entry = KeyEntry()
    @State private var isChecking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                SymbolTile(symbol: "key.fill", tint: DS.Palette.groupKey)
                Text(
                    localized(.Strap.keyReplaceNote)
                )
                .lead()
                KeyField(entry: $entry, submit: save)
                if let problem = strap.problem { StrapProblemView(problem: problem) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.screen)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(DS.Palette.background)
        .navigationTitle(localized(.Strap.key))
        .navigationBarTitleDisplayMode(.inline)
        .bottomActions {
            Button(action: save) {
                if isChecking {
                    BusyLabel(localized(.Strap.keyChecking))
                } else {
                    Text(localized(.Strap.keySaveAndConnect))
                }
            }
            .buttonStyle(PrimaryButtonStyle(isWide: true))
            .disabled(entry.key == nil || isChecking)
        }
        .onChange(of: strap.isConnected) { _, isConnected in if isChecking, isConnected { dismiss() } }
        .onChange(of: strap.problem) { _, problem in if problem != nil { isChecking = false } }
    }

    private func save() {
        guard let key = entry.key else { return }
        entry.forget()
        isChecking = true
        Task {
            await strap.setKey(key)
            if strap.problem == .keychain { isChecking = false }
        }
    }
}
