import Foundation

/// Where the strap's CoreBluetooth identifier is kept between launches. It is made up by this phone or Mac,
/// is not the MAC address and means nothing on another device.
public struct StrapMemory: Sendable {
    let load: @Sendable () -> UUID?
    let save: @Sendable (UUID?) -> Void

    public init(load: @escaping @Sendable () -> UUID?, save: @escaping @Sendable (UUID?) -> Void) {
        self.load = load
        self.save = save
    }

    /// `suiteName` nil is the standard defaults of the app or tool.
    public static func userDefaults(suiteName: String? = nil, key: String = "strapIdentifier") -> StrapMemory {
        let defaults: @Sendable () -> UserDefaults = { suiteName.flatMap(UserDefaults.init) ?? .standard }
        return StrapMemory(
            load: { defaults().string(forKey: key).flatMap(UUID.init) },
            save: { defaults().set($0?.uuidString, forKey: key) })
    }
}
