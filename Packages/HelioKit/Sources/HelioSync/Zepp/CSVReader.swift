import Foundation

/// Reads a CSV file of somebody else line by line: with commas, semicolons or tabs, quoted or not, with or without a
/// byte order mark.
struct CSVReader {
    /// Lowercase and without units and punctuation: "sportTime(s)" is "sporttime".
    private(set) var header: [String] = []
    private let bytes: Data
    private let separator: UInt8
    private var position: Int

    private static let quote = UInt8(ascii: "\"")
    private static let backslash = UInt8(ascii: "\\")
    private static let lineEnds: Set<UInt8> = [10, 13]

    /// Nil when there is no line that could be a header.
    init?(_ data: Data) {
        var data = data
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else { return nil }
            data = Data(text.utf8)
        }
        bytes = data
        position = data.startIndex + (data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        while position < data.endIndex, Self.lineEnds.contains(data[position]) { position += 1 }
        let line = data[position..<(data[position...].firstIndex(where: Self.lineEnds.contains) ?? data.endIndex)]
        let separators = [",", ";", "\t"].map { UInt8(ascii: $0) }
        guard !line.isEmpty,
            let separator = separators.max(by: { a, b in line.count { $0 == a } < line.count { $0 == b } })
        else { return nil }
        self.separator = separator
        guard let names = next() else { return nil }
        header = names.map(Self.normalized)
    }

    private static func normalized(_ name: String) -> String {
        let withoutUnit = name.prefix { $0 != "(" && $0 != "[" }
        return String(withoutUnit.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    /// The fields of the next line that is not empty. A line always ends at its end, also inside quotes, so a broken
    /// quote costs one line and not the rest of the file.
    mutating func next() -> [String]? {
        while position < bytes.endIndex, Self.lineEnds.contains(bytes[position]) { position += 1 }
        guard position < bytes.endIndex else { return nil }
        var fields: [String] = []
        var field: [UInt8] = []
        var isQuoted = false
        while position < bytes.endIndex, !Self.lineEnds.contains(bytes[position]) {
            let byte = bytes[position]
            let following = position + 1 < bytes.endIndex ? bytes[position + 1] : nil
            if isQuoted {
                // Both ways to write a quote inside quotes; Zepp was seen to use the second one.
                if (byte == Self.quote || byte == Self.backslash) && following == Self.quote {
                    field.append(Self.quote)
                    position += 1
                } else if byte == Self.quote {
                    isQuoted = false
                } else {
                    field.append(byte)
                }
            } else if byte == Self.quote {
                isQuoted = true
            } else if byte == separator {
                fields.append(String(decoding: field, as: UTF8.self))
                field.removeAll(keepingCapacity: true)
            } else {
                field.append(byte)
            }
            position += 1
        }
        fields.append(String(decoding: field, as: UTF8.self))
        return fields.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
