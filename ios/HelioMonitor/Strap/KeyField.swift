import HelioLanguage
import SwiftUI
import UIKit

/// Hidden field for the auth key, with a hint about its length and a button to paste it.
struct KeyField: View {
    @Binding var entry: KeyEntry
    let submit: () -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
                : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
            layout {
                SecureField(
                    localized(.Strap.key), text: $entry.text,
                    prompt: Text(localized(.Strap.keyPrompt)).foregroundStyle(DS.Palette.textSecondary)
                )
                .font(DS.Typography.body)
                .foregroundStyle(DS.Palette.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .privacySensitive()
                .focused($isFocused)
                .onSubmit { if entry.key != nil { submit() } }
                .frame(minHeight: DS.Size.touch)
                .accessibilityIdentifier("key-field")
                PasteButton(payloadType: String.self) { texts in
                    entry.text = texts.first ?? ""
                    entry.pasteboardChange = UIPasteboard.general.changeCount
                    isFocused = false
                }
                .buttonBorderShape(.capsule)
                .tint(DS.Palette.surfaceRaised.color)
            }
            Rectangle().fill(DS.Palette.line).frame(height: DS.Size.hairline)
            Text(entry.hint)
                .font(DS.Typography.label)
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
    }
}

extension KeyEntry {
    /// Removes the key from the field, and from the clipboard unless something else was copied since.
    @MainActor mutating func forget() {
        if let pasteboardChange, UIPasteboard.general.changeCount == pasteboardChange {
            UIPasteboard.general.items = []
        }
        self = KeyEntry()
    }
}
