import Foundation
import HelioLanguage
import HelioTestSupport
import Testing

struct LanguageTests {
    @Test(.language(.polish)) func aTestCanBeInPolish() {
        #expect(Language.current == .polish)
        #expect(1234.5.formatted(.number.locale(Language.current.locale)) == "1234,5")
    }

    @Test(.language(.english)) func aTestCanBeInEnglish() async {
        #expect(Language.current == .english)
        // Also in the tasks it starts.
        async let child = Language.current
        #expect(await child == .english)
        #expect(1234.5.formatted(.number.locale(Language.current.locale)) == "1,234.5")
    }

    @Test func onlyPolishAndEnglish() {
        let languages = [Language.phone, .polish, .english].map(\.locale.language.languageCode)
        #expect(languages.allSatisfy { $0 == .polish || $0 == .english })
    }
}
