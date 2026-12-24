import HelioLanguage
import Testing

/// `@Test(.language(.english))`: the whole test or suite runs in this language.
/// The app has a copy in `ios/HelioMonitorTests`, which cannot see this target.
public struct LanguageTrait: TestTrait, SuiteTrait, TestScoping {
    let language: Language

    public func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await Language.$current.withValue(language) { try await function() }
    }
}

extension Trait where Self == LanguageTrait {
    public static func language(_ language: Language) -> Self { LanguageTrait(language: language) }
}
