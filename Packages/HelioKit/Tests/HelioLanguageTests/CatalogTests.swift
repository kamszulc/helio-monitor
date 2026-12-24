import Foundation
import Testing

/// Every string catalog of the repository, in the app and in the package.
struct CatalogTests {
    private struct Catalog: Decodable {
        let sourceLanguage: String
        let strings: [String: Entry]
    }

    private struct Entry: Decodable {
        var extractionState: String?
        var localizations: [String: Localization]?
    }

    private struct Localization: Decodable {
        var stringUnit: Unit?
        var variations: Variations?
    }

    private struct Variations: Decodable { var plural: [String: Form]? }
    private struct Form: Decodable { let stringUnit: Unit }

    private struct Unit: Decodable {
        let state: String
        let value: String
    }

    /// The forms a whole number needs. Polish "other" is for fractions, but a catalog without it does not compile.
    private static let forms = ["en": ["one", "other"], "pl": ["few", "many", "one", "other"]]

    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func files(_ type: String) throws -> [URL] {
        try ["ios/HelioMonitor", "Packages/HelioKit/Sources"].flatMap { folder in
            let files = try #require(
                FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            return files.compactMap { $0 as? URL }.filter { $0.pathExtension == type }
        }
    }

    @Test func everyKeyHasBothLanguages() throws {
        let files = try Self.files("xcstrings")
        #expect(files.count >= 19)
        // The name of a file is the name of its table and of the namespace in code.
        #expect(Set(files.map(\.lastPathComponent)).count == files.count)
        for file in files {
            #expect(try Self.problems(in: Data(contentsOf: file)) == [], "\(file.lastPathComponent)")
        }
    }

    @Test func gapsInACatalogAreFound() throws {
        func problems(_ localizations: String) throws -> [String] {
            let text = #"{"sourceLanguage": "en", "strings": {"key": {"localizations": {\#(localizations)}}}}"#
            return try Self.problems(in: Data(text.utf8))
        }
        func text(_ language: String, _ value: String, state: String = "translated") -> String {
            #""\#(language)": {"stringUnit": {"state": "\#(state)", "value": "\#(value)"}}"#
        }
        #expect(try problems([text("en", "Sleep"), text("pl", "Sen")].joined(separator: ",")) == [])
        #expect(try problems(text("en", "Sleep")) == ["key: no pl"])
        #expect(try problems(text("pl", "Sen")) == ["key: no en"])
        #expect(try problems([text("en", "Sleep"), text("pl", " ")].joined(separator: ",")) == ["key: empty pl"])
        #expect(
            try problems([text("en", "Sleep"), text("pl", "Sleep", state: "new")].joined(separator: ","))
                == ["key: new pl"])
        #expect(
            try problems([text("en", "%(a)@ to %(b)@"), text("pl", "od %(a)@")].joined(separator: ","))
                == ["key: other placeholders in pl"])
        let polish =
            #""pl": {"variations": {"plural": {"one": {"stringUnit": {"state": "translated", "value": "x"}}}}}"#
        #expect(try problems([text("en", "x"), polish].joined(separator: ",")) == ["key: plural forms of pl: one"])
    }

    /// Texts belong to a catalog. The names here are the same in both languages.
    @Test func noTextIsWrittenInTheCode() throws {
        let names: Set = ["Firmware", "GRDB", "Helio Monitor", "Helio Strap", "OK", "SpO₂", "VO₂max"]
        let polish = /"[^"]*[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ][^"]*"/
        let shown =
            /(?:Text|Button|Label|Toggle|TextField|Picker|Section|Row|Group|Title|Label|Hint|Value|Subtitle)\("([^"\\]*\p{L}{2}[^"\\]*)"/
        var found: [String] = []
        for file in try Self.files("swift") {
            let lines = try String(contentsOf: file, encoding: .utf8).split(
                separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() {
                let code = line.firstRange(of: /(^|\s)\/\//).map { line[..<$0.lowerBound] } ?? line
                let isText = code.matches(of: shown).contains { !names.contains(String($0.1)) }
                if isText || code.contains(polish) || code.contains("String(localized:") && !code.contains("resource") {
                    found.append("\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        #expect(found == [])
    }

    private static func problems(in data: Data) throws -> [String] {
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        var problems = catalog.sourceLanguage == "en" ? [] : ["source language is \(catalog.sourceLanguage)"]
        for (key, entry) in catalog.strings.sorted(by: { $0.key < $1.key }) {
            if entry.extractionState == "stale" { problems.append("\(key): stale") }
            var placeholders: [String: Set<[String]>] = [:]
            for language in ["en", "pl"] {
                guard let localization = entry.localizations?[language] else {
                    problems.append("\(key): no \(language)")
                    continue
                }
                let plural = localization.variations?.plural
                if let plural, plural.keys.sorted() != forms[language] {
                    problems.append(
                        "\(key): plural forms of \(language): \(plural.keys.sorted().joined(separator: ", "))")
                }
                let units = (plural?.values.map(\.stringUnit) ?? []) + [localization.stringUnit].compactMap(\.self)
                if units.isEmpty || units.contains(where: { $0.value.allSatisfy(\.isWhitespace) }) {
                    problems.append("\(key): empty \(language)")
                }
                problems += units.filter { $0.state != "translated" }.map { "\(key): \($0.state) \(language)" }
                placeholders[language] = Set(units.map { Self.placeholders(in: $0.value) })
            }
            if let english = placeholders["en"], let polish = placeholders["pl"], english != polish {
                problems.append("\(key): other placeholders in pl")
            }
        }
        return problems
    }

    /// "%(count)lld", "%1$@", sorted: the languages may have them in another order. "%%" is a plain percent sign.
    private static func placeholders(in text: String) -> [String] {
        text.replacing("%%", with: "").matches(of: /%(?:\([^)]*\)|\d+\$)?(?:lld|@|[.\d]*l?f)/)
            .map { String($0.output) }.sorted()
    }
}
