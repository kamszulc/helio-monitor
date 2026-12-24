import HelioProtocol

/// Why the radio link could not be made or used. A link that simply broke is `StrapError.connectionLost`.
/// Descriptions are English, for logs; screens use `BluetoothStatus`.
public enum BluetoothError: Error, Equatable, Sendable {
    case bluetoothOff
    /// The user refused Bluetooth access or took it back.
    case noPermission
    /// This device has no Bluetooth LE, for example the iOS simulator.
    case unsupported
    /// The strap did not show up. One held by another phone may stay invisible, so it can also mean "busy".
    case notFound
    /// The strap is there, but does not let us in or drops us before the channel is open.
    case busy
    /// The device has the strap's name, but not its channel characteristics.
    case unexpectedDevice
    case missingCharacteristic(StrapCharacteristic)
    /// CoreBluetooth or the strap refused an operation. `reason` is an error domain and code.
    case operationFailed(reason: String)
    /// An operation never ended. The link was closed, because its state is unknown.
    case operationTimedOut
}

extension BluetoothError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .bluetoothOff: "Bluetooth is off"
        case .noPermission: "No permission to use Bluetooth"
        case .unsupported: "Bluetooth LE is not available on this device"
        case .notFound: "The strap was not found"
        case .busy: "The strap was found, but the connection could not be opened"
        case .unexpectedDevice: "The device does not have the strap's channel"
        case .missingCharacteristic(let characteristic): "The strap does not have \(characteristic)"
        case .operationFailed(let reason): "A Bluetooth operation failed: \(reason)"
        case .operationTimedOut: "A Bluetooth operation did not end in time"
        }
    }
}
