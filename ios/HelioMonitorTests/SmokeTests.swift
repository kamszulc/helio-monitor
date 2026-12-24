import Foundation
import Testing

@testable import HelioMonitor

@Test func infoPlistDeclaresBluetoothUsageAndDarkMode() {
    let info = Bundle.main.infoDictionary ?? [:]
    #expect(info["NSBluetoothAlwaysUsageDescription"] as? String != nil)
    #expect(info["UIBackgroundModes"] as? [String] == ["bluetooth-central", "fetch"])
    #expect(info["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [StrapService.refreshTaskID])
    #expect(info["UIUserInterfaceStyle"] as? String == "Dark")
}

@Test func identifiersComeFromTheBundleId() throws {
    let bundleID = try #require(Bundle.main.bundleIdentifier)
    #expect(KeychainKeyStore().service == "\(bundleID).authkey")
    #expect(StrapService.refreshTaskID == "\(bundleID).refresh")
}
