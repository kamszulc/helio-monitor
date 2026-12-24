import Testing

@testable import HelioBLE

@Test func identifiersAreTheBundleIdWithASuffix() {
    let names = AppIdentifiers(bundleIdentifier: "org.test.app")
    #expect(names.authKeyService == "org.test.app.authkey")
    #expect(names.refreshTask == "org.test.app.refresh")
    #expect(names.strapRestore == "org.test.app.strap")
    #expect(names.logSubsystem == "org.test.app")
    #expect(names.bluetoothQueue == "org.test.app.bluetooth")
}

@Test func identifiersWithoutABundleIdUseTheNeutralOne() {
    #expect(AppIdentifiers(bundleIdentifier: nil) == AppIdentifiers(bundleIdentifier: "com.example.heliomonitor"))
}
