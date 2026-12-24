import Foundation

/// The names the app gives to things the system keeps for it, all made from its bundle id, so that no id is
/// written into the code. They must stay the same between versions: a different name loses the stored key and
/// the connection iOS restores.
public struct AppIdentifiers: Equatable, Sendable {
    /// What a process without a bundle id gets, for example the package tests.
    public static let fallbackBundleIdentifier = "com.example.heliomonitor"
    public static let current = AppIdentifiers(bundleIdentifier: Bundle.main.bundleIdentifier)

    public let authKeyService: String
    /// Also listed in Info.plist, under `BGTaskSchedulerPermittedIdentifiers`.
    public let refreshTask: String
    public let strapRestore: String
    public let logSubsystem: String
    public let bluetoothQueue: String

    public init(bundleIdentifier: String?) {
        let base = bundleIdentifier ?? Self.fallbackBundleIdentifier
        authKeyService = "\(base).authkey"
        refreshTask = "\(base).refresh"
        strapRestore = "\(base).strap"
        logSubsystem = base
        bluetoothQueue = "\(base).bluetooth"
    }
}
