/// The strap's characteristics the app uses (unstrap docs/protocol/01 §1.1).
public enum StrapCharacteristic: Hashable, Sendable {
    /// `FEE0/0016`: the phone writes chunks, the strap notifies ACKs and the version reply.
    case channelControl
    /// `FEE0/0017`: the strap notifies chunks, the phone writes ACKs.
    case channelData
    /// `FEE0/0005`: history data packets.
    case historyData
    /// `180D/2A37`: standard heart rate measurement.
    case heartRateMeasurement
    /// `180D/2A39`: heart rate control point.
    case heartRateControl
    /// `180A/2A28`: firmware version, read only.
    case firmwareRevision
}

public struct StrapNotification: Equatable, Sendable {
    public let characteristic: StrapCharacteristic
    public let value: [UInt8]

    public init(characteristic: StrapCharacteristic, value: [UInt8]) {
        self.characteristic = characteristic
        self.value = value
    }
}

/// The radio link under a `StrapSession`: CoreBluetooth in the app and the probe, `SimulatedStrap` in tests.
///
/// Rules for implementations:
/// - Only `StrapSession` writes; it lets through nothing outside `AllowedCommands`.
/// - Every `async` call reacts to task cancellation. Except for `connect`, whose time limit the session sets,
///   the transport also limits how long a single call may take.
/// - Calls made without a link throw, `StrapError.connectionLost` when there is no better reason.
public protocol StrapTransport: Sendable {
    /// The longest value one write can carry (ATT MTU - 3).
    var maximumWriteLength: Int { get async }

    /// Finds the strap, connects and turns on notifications of `channelControl` and `channelData`.
    /// The returned stream delivers notifications in order. It finishes when the link is gone, with an error
    /// if the reason is known.
    func connect() async throws -> AsyncThrowingStream<StrapNotification, any Error>

    /// Writes made one after another reach the strap in that order.
    func write(_ value: [UInt8], to characteristic: StrapCharacteristic) async throws

    func read(_ characteristic: StrapCharacteristic) async throws -> [UInt8]

    func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic) async throws

    /// Also abandons a connection attempt. Safe to call at any time and from a cancelled task.
    func disconnect() async
}
