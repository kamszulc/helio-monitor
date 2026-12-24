import Foundation
import HelioDemo
import HelioStore
import Testing

@testable import HelioMonitor

@Test func launchArgumentsChooseScenarioAndDay() throws {
    let name = "DemoTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(DemoLaunch.scenario(defaults) == nil)
    defaults.set("slaba-noc", forKey: "dane")
    defaults.set("2026-12-10", forKey: "dane-dzien")
    #expect(DemoLaunch.scenario(defaults) == .weakNight)
    let warsaw = try #require(TimeZone(identifier: "Europe/Warsaw"))
    #expect(DemoLaunch.now(defaults, timeZone: warsaw) == Date(timeIntervalSince1970: 1_796_892_060))
    defaults.set("nie-ma-takiego", forKey: "dane")
    #expect(DemoLaunch.scenario(defaults) == nil)
}

/// Loading and changing sample data must not create or change anything where the real data lives.
@Test func demoLeavesRealDataAlone() async throws {
    func realFiles() -> [String: Date] {
        let folder = HelioDatabase.defaultURL.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Dictionary(
            uniqueKeysWithValues: files.map { file in
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                return (file.lastPathComponent, values?.contentModificationDate ?? .distantPast)
            })
    }
    let before = realFiles()
    let data = try await AppData.demo(DemoData(.fiveNights, now: DemoLaunch.now()))
    try await data.database.save(UserProfile(birthYear: 1980))
    #expect(data.demo?.scenario == .fiveNights)
    #expect(realFiles() == before)
}

@Test func demoClockStartsInTheScenario() async throws {
    let now = Date(timeIntervalSince1970: 1_796_892_060)
    let data = try await AppData.demo(DemoData(.firstDay, now: now))
    #expect(abs(data.now.timeIntervalSince(now)) < 60)
}
