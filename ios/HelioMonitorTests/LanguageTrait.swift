import HelioLanguage
import Testing

/// `@Test(.language(.english))`: the whole test or suite runs in this language.
/// A copy of the one in `HelioTestSupport`, which no product of the package contains.
struct LanguageTrait: TestTrait, SuiteTrait, TestScoping {
    let language: Language

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await Language.$current.withValue(language) { try await function() }
    }
}

extension Trait where Self == LanguageTrait {
    static func language(_ language: Language) -> Self { LanguageTrait(language: language) }
}
