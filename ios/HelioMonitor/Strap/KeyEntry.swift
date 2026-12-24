import HelioLanguage
import HelioProtocol

/// The key as it is being typed. Printing it never shows the text.
struct KeyEntry: Equatable, CustomStringConvertible, CustomReflectable {
    var text = ""
    /// Set when the key was pasted, so that only that copy is removed later.
    var pasteboardChange: Int?

    var key: AuthKey? { try? AuthKey(hex: text) }

    /// What is wrong or missing. The field hides the characters, so their number helps to spot a bad paste.
    var hint: String {
        let count = characters.count
        if count == 0 { return localized(.Strap.keyHintEmpty) }
        if !characters.allSatisfy(\.isHexDigit) { return localized(.Strap.keyHintCharacters) }
        if key != nil { return localized(.Strap.keyHintComplete) }
        return localized(.Strap.keyHintTyped(count: count, total: AuthKey.byteCount * 2))
    }

    private var characters: Substring {
        let text = text.filter { !$0.isWhitespace }
        return text.lowercased().hasPrefix("0x") ? text.dropFirst(2) : text[...]
    }

    var description: String { "KeyEntry(hidden)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}
