@preconcurrency import CoreBluetooth
import HelioProtocol

/// `RadioCentral` on CoreBluetooth. Creating it makes the system ask for Bluetooth permission.
final class CoreBluetoothCentral: NSObject, RadioCentral {
    private let handler: @Sendable (RadioEvent) -> Void
    private var manager: CBCentralManager!
    /// CoreBluetooth does not keep peripherals alive by itself.
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    private var characteristics: [StrapCharacteristic: CBCharacteristic] = [:]
    private var servicesLeft = 0
    private var hasWritten = false
    private let queue: DispatchSerialQueue

    private static let mainService = CBUUID(string: "FEE0")
    private static let services = [mainService, CBUUID(string: "180D"), CBUUID(string: "180A")]
    private static let identifiers: [StrapCharacteristic: CBUUID] = [
        .channelControl: CBUUID(string: "00000016-0000-3512-2118-0009AF100700"),
        .channelData: CBUUID(string: "00000017-0000-3512-2118-0009AF100700"),
        .historyData: CBUUID(string: "00000005-0000-3512-2118-0009AF100700"),
        .heartRateMeasurement: CBUUID(string: "2A37"),
        .heartRateControl: CBUUID(string: "2A39"),
        .firmwareRevision: CBUUID(string: "2A28"),
    ]
    private static let names = Dictionary(uniqueKeysWithValues: identifiers.map { ($1, $0) })

    /// - Parameter restoreIdentifier: Lets iOS start the app again when something happens to its connections. Needs
    ///   the `bluetooth-central` background mode; ignored on macOS.
    init(
        queue: DispatchSerialQueue, restoreIdentifier: String? = nil, handler: @escaping @Sendable (RadioEvent) -> Void
    ) {
        self.handler = handler
        self.queue = queue
        super.init()
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
        #if os(iOS)
            if let restoreIdentifier { options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier }
        #endif
        manager = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    // MARK: - RadioCentral

    func startScan() {
        // No service filter: whether the strap advertises FEE0 is not known yet. Duplicates are on, because
        // the name can come later than the first report. In the background iOS finds nothing this way.
        manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func stopScan() { if manager.state == .poweredOn { manager.stopScan() } }

    func systemConnectedDevices() -> [RadioDevice] {
        manager.retrieveConnectedPeripherals(withServices: [Self.mainService]).map { peripheral in
            peripherals[peripheral.identifier] = peripheral
            return RadioDevice(id: peripheral.identifier, name: peripheral.name)
        }
    }

    func canConnect(to id: UUID) -> Bool {
        if peripherals[id] == nil {
            peripherals[id] = manager.retrievePeripherals(withIdentifiers: [id]).first
        }
        return peripherals[id] != nil
    }

    func connect(to id: UUID) {
        guard let peripheral = peripherals[id] else { return }
        active = peripheral
        characteristics = [:]
        hasWritten = false
        peripheral.delegate = self
        if peripheral.state == .connected {
            // A pending connection of an earlier launch succeeded before anybody listened.
            queue.async { [handler] in handler(.connected(id)) }
        } else {
            manager.connect(peripheral)
        }
    }

    func cancelConnection(to id: UUID) {
        guard manager.state == .poweredOn, let peripheral = peripherals[id] else { return }
        manager.cancelPeripheralConnection(peripheral)
    }

    func discoverCharacteristics() { active?.discoverServices(Self.services) }

    func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic) {
        guard let target = characteristics[characteristic] else { return }
        active?.setNotifyValue(enabled, for: target)
    }

    func read(_ characteristic: StrapCharacteristic) {
        guard let target = characteristics[characteristic] else { return }
        active?.readValue(for: target)
    }

    /// The same choice as Android's default, which Zepp and unstrap rely on.
    func needsResponse(_ characteristic: StrapCharacteristic) -> Bool {
        characteristics[characteristic]?.properties.contains(.writeWithoutResponse) != true
    }

    /// Before the first write CoreBluetooth may say "no" and never report a change.
    var canWriteWithoutResponse: Bool { !hasWritten || active?.canSendWriteWithoutResponse == true }

    func write(_ value: [UInt8], to characteristic: StrapCharacteristic, withResponse: Bool) {
        guard let target = characteristics[characteristic] else { return }
        if !withResponse { hasWritten = true }
        active?.writeValue(Data(value), for: target, type: withResponse ? .withResponse : .withoutResponse)
    }

    /// For writes with response CoreBluetooth reports 512, which it would split into a "long write".
    var maximumWriteLength: Int { active?.maximumWriteValueLength(for: .withoutResponse) ?? 20 }

    // MARK: - Helpers

    /// Domain and code only: a localized text could contain names.
    private static func describe(_ error: (any Error)?) -> String? {
        error.map { ($0 as NSError).domain + " " + String(($0 as NSError).code) }
    }

    private func reportCharacteristics(failure: String? = nil) {
        handler(.characteristics(Set(characteristics.keys), failure: failure))
    }
}

extension CoreBluetoothCentral: CBCentralManagerDelegate {
    #if os(iOS)
        func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
            let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
            for peripheral in restored { peripherals[peripheral.identifier] = peripheral }
            handler(.restored(connected: Set(restored.filter { $0.state == .connected }.map(\.identifier))))
        }
    #endif

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state: RadioState =
            switch central.state {
            case .poweredOn: .poweredOn
            case .poweredOff: .poweredOff
            case .unauthorized: .unauthorized
            case .unsupported: .unsupported
            case .unknown, .resetting: .unknown
            @unknown default: .unknown
            }
        if state != .poweredOn {
            // CoreBluetooth invalidates all its objects.
            peripherals = [:]
            active = nil
            characteristics = [:]
        }
        handler(.state(state))
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
        rssi: NSNumber
    ) {
        peripherals[peripheral.identifier] = peripheral
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let device = RadioDevice(
            id: peripheral.identifier, name: name, advertisesMainService: services.contains(Self.mainService))
        handler(.found(device, signal: rssi.intValue))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        handler(.connected(peripheral.identifier))
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?
    ) {
        handler(.failedToConnect(peripheral.identifier, failure: Self.describe(error) ?? "no reason"))
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        handler(.disconnected(peripheral.identifier, failure: Self.describe(error)))
    }
}

extension CoreBluetoothCentral: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard peripheral === active else { return }
        let services = peripheral.services ?? []
        servicesLeft = services.count
        guard error == nil, !services.isEmpty else { return reportCharacteristics(failure: Self.describe(error)) }
        for service in services {
            peripheral.discoverCharacteristics(Array(Self.identifiers.values), for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?
    ) {
        guard peripheral === active else { return }
        for characteristic in service.characteristics ?? [] {
            if let name = Self.names[characteristic.uuid] { characteristics[name] = characteristic }
        }
        servicesLeft -= 1
        // A failure in a secondary service only leaves its characteristics out.
        if servicesLeft == 0 { reportCharacteristics() }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === active, invalidatedServices.contains(where: { $0.uuid == Self.mainService })
        else { return }
        // Our characteristics are dead; a new connection finds them again.
        cancelConnection(to: peripheral.identifier)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard peripheral === active, let name = Self.names[characteristic.uuid] else { return }
        handler(.notificationsChanged(name, failure: Self.describe(error)))
    }

    func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard peripheral === active, let name = Self.names[characteristic.uuid] else { return }
        handler(.wrote(name, failure: Self.describe(error)))
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard peripheral === active, let name = Self.names[characteristic.uuid] else { return }
        handler(.value(name, [UInt8](characteristic.value ?? Data()), failure: Self.describe(error)))
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if peripheral === active { handler(.readyToWrite) }
    }
}
