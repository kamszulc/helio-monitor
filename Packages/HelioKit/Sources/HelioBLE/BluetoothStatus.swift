import HelioLanguage

/// What the radio link is doing, for screens. `connected` means the link itself; whether the strap accepted
/// the key is known to `StrapSession`.
public enum BluetoothStatus: Equatable, Sendable {
    case disconnected
    case bluetoothOff
    case noPermission
    case unsupported
    case searching
    case connecting
    case notFound
    case busy
    case connected

    /// Short name of the state.
    public var title: String {
        switch self {
        case .disconnected: localized(.Bluetooth.statusDisconnected)
        case .bluetoothOff: localized(.Bluetooth.statusOff)
        case .noPermission: localized(.Bluetooth.statusNoPermission)
        case .unsupported: localized(.Bluetooth.statusUnsupported)
        case .searching: localized(.Bluetooth.statusSearching)
        case .connecting: localized(.Bluetooth.statusConnecting)
        case .notFound: localized(.Bluetooth.statusNotFound)
        case .busy: localized(.Bluetooth.statusBusy)
        case .connected: localized(.Bluetooth.statusConnected)
        }
    }

    /// What the user can do about it. Nil when there is nothing to do.
    public var advice: String? {
        switch self {
        case .disconnected, .searching, .connecting, .connected: nil
        case .bluetoothOff: localized(.Bluetooth.adviceOff)
        case .noPermission: localized(.Bluetooth.adviceNoPermission)
        case .unsupported: localized(.Bluetooth.adviceUnsupported)
        case .notFound: localized(.Bluetooth.adviceNotFound)
        case .busy: localized(.Bluetooth.adviceBusy)
        }
    }

    /// The state in which a link that ended with `error` leaves the transport.
    init(after error: any Error) {
        switch error as? BluetoothError {
        case .bluetoothOff: self = .bluetoothOff
        case .noPermission: self = .noPermission
        case .unsupported: self = .unsupported
        case .notFound, .unexpectedDevice: self = .notFound
        case .busy: self = .busy
        case .missingCharacteristic, .operationFailed, .operationTimedOut, nil: self = .disconnected
        }
    }
}
