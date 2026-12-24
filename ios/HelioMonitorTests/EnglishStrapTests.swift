import Foundation
import HelioDemo
import HelioLanguage
import HelioProtocol
import HelioStore
import Testing

@testable import HelioMonitor

/// The strap, the setup, the import and the export in English. Polish is what the other tests read.
@MainActor @Suite(.language(.english)) struct EnglishStrapTests {
    private final class Notifications: NotificationScheduling {
        var texts: [String] = []
        func requestPermission() async throws -> Bool { true }
        func schedule(id: String, title: String, body: String, after interval: TimeInterval) async throws {
            texts = [title, body]
        }
        func cancel(id: String) {}
    }

    @Test func problemsOfTheStrap() {
        #expect(StrapProblem.wrongKey.title == "The strap did not accept the key")
        #expect(StrapProblem.link(.busy).title == "The strap is busy")
        #expect(StrapProblem.link(.busy).advice == "Close Zepp and try again.")
        #expect(StrapProblem.incomplete([.sleep, .hrvRMSSD]).advice.hasPrefix("Missing: sleep, HRV."))
        #expect(AlarmProblem.full.title == "The strap has no room for another alarm")
    }

    @Test func alarmsInWords() {
        #expect(AlarmText.shortDays == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        #expect(AlarmText.longDays.first == "Monday")
    }

    @Test func theReminder() async throws {
        let defaults = try #require(UserDefaults(suiteName: "english-reminder"))
        defer { defaults.removePersistentDomain(forName: "english-reminder") }
        let notifications = Notifications()
        let reminder = SyncReminder(notifications: notifications, defaults: defaults)
        #expect(try await reminder.enable(lastSync: nil))
        #expect(notifications.texts.first == "Data has been waiting on the strap for 30 hours")
        #expect(notifications.texts.last?.hasPrefix("Open Helio Monitor near the strap and sync. The strap") == true)
    }

    @Test func theKeyAsItIsTyped() {
        #expect(KeyEntry(text: "ab").hint == "2 of 32 characters entered.")
        #expect(KeyEntry(text: "zz").hint == "The key can only have digits and letters a to f.")
        #expect(SetupStep.strap.subtitle == "Step 2 of 4")
    }

    @Test func theImport() {
        #expect(ImportText.steps.count == 3)
        #expect(ImportText.promise.hasPrefix("Helio Monitor does not open"))
    }

    @Test func theExport() async throws {
        #expect(ExportRequest.Span.allCases.map(\.title) == ["7 days", "30 days", "90 days", "All"])
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let files = try #require(
            try await ExportFiles.make(ExportRequest(kinds: [.sleep, .steps], span: .week), from: data))
        defer { files.remove() }
        #expect(files.urls.first?.lastPathComponent == "sample-data-daily-values.csv")
        for url in files.urls {
            #expect(url.lastPathComponent.hasPrefix("sample-data-"))
            let rows = String(decoding: try Data(contentsOf: url), as: UTF8.self).split(separator: "\r\n")
            #expect(rows.first?.hasSuffix(",Note") == true)
            #expect(rows.dropFirst().allSatisfy { $0.hasSuffix(",sample data") })
        }
    }
}
