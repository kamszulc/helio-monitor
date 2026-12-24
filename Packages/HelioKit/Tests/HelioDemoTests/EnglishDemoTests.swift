import Foundation
import HelioDemo
import HelioLanguage
import HelioTestSupport
import Testing

/// The made-up names follow the language of the app.
@Test(.language(.english)) func sampleDataInEnglish() async throws {
    let database = try await DemoData(.goodNight, now: DemoData.morning()).makeDatabase()
    #expect(try await database.partnerName() == "Alex")
}
