import Dispatch
import Foundation
import HelioProtocol

enum RadioState: Equatable, Sendable {
    /// Not known yet (also while the permission question is on screen) or restarting.
    case unknown
    case poweredOn
    case poweredOff
    case unauthorized
    case unsupported
}

struct RadioDevice: Equatable, Sendable {
    let id: UUID
    let name: String?
    /// Its advertisement lists the strap's main service, `FEE0`.
    var advertisesMainService = false
}

/// What the central reports. `failure` is an error domain and code, nil on success.
enum RadioEvent: Sendable {
    /// iOS started the app again to go on with Bluetooth work. Lists devices still connected from before. Comes
    /// first, before any state.
    case restored(connected: Set<UUID>)
    case state(RadioState)
    case found(RadioDevice, signal: Int)
    case connected(UUID)
    case failedToConnect(UUID, failure: String)
    case disconnected(UUID, failure: String?)
    /// The answer to `discoverCharacteristics`.
    case characteristics(Set<StrapCharacteristic>, failure: String?)
    case notificationsChanged(StrapCharacteristic, failure: String?)
    /// A write with response has ended.
    case wrote(StrapCharacteristic, failure: String?)
    /// A notification or the answer to a read.
    case value(StrapCharacteristic, [UInt8], failure: String?)
    /// Writes without response are possible again.
    case readyToWrite
}

/// The part of `CBCentralManager` and `CBPeripheral` that `BluetoothTransport` needs, without any decisions of
/// its own, so that the transport can be tested without radio.
///
/// Used only on the queue it was created with. Events come on that queue too, never from inside a call.
/// Characteristic operations concern the device connected last.
protocol RadioCentral: AnyObject {
    func startScan()
    func stopScan()
    /// Straps and similar devices some app on this phone or Mac is connected to already.
    func systemConnectedDevices() -> [RadioDevice]
    /// Whether `connect` can be called with an identifier remembered from an earlier launch.
    func canConnect(to id: UUID) -> Bool
    /// Never gives up on its own, also while the app is suspended or after iOS ended it.
    func connect(to id: UUID)
    func cancelConnection(to id: UUID)

    func discoverCharacteristics()
    func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic)
    func read(_ characteristic: StrapCharacteristic)
    func needsResponse(_ characteristic: StrapCharacteristic) -> Bool
    var canWriteWithoutResponse: Bool { get }
    func write(_ value: [UInt8], to characteristic: StrapCharacteristic, withResponse: Bool)
    /// ATT MTU - 3.
    var maximumWriteLength: Int { get }
}

typealias MakeRadioCentral =
    @Sendable (_ queue: DispatchSerialQueue, _ handler: @escaping @Sendable (RadioEvent) -> Void) -> any RadioCentral
