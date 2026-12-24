/// A strap noticed by `BluetoothTransport.scan(for:)`. Without its name or identifier, which could tell whose it is.
public struct StrapSighting: Equatable, Sendable {
    /// The strap that accepted the key before.
    public let isRemembered: Bool
    /// Some app on this device holds a connection already.
    public let isConnectedToSystem: Bool
    /// 0 when it was only found among the system's connections.
    public internal(set) var advertisements = 0
    /// Of the last advertisement, in dBm.
    public internal(set) var signal: Int?
    /// Whether a scan with a `FEE0` filter would find it.
    public internal(set) var advertisesMainService = false

    init(isRemembered: Bool, isConnectedToSystem: Bool) {
        self.isRemembered = isRemembered
        self.isConnectedToSystem = isConnectedToSystem
    }
}
