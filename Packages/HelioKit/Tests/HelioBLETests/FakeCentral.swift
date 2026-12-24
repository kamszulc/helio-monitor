import Dispatch
import Foundation
import HelioProtocol
import HelioTestSupport
import os

@testable import HelioBLE

/// A radio without a radio. Answers like CoreBluetooth unless a test takes an answer away with `ignore`, and
/// records every call. With a `strap` behind it, writes reach the simulated strap and its notifications come back.
final class FakeCentral: RadioCentral, Sendable {
    enum Call: Hashable, Sendable {
        case scan, stopScan, connect, cancel, discover, read
        case subscribe(StrapCharacteristic, Bool)
        case write([UInt8], withResponse: Bool)
    }

    struct State {
        var radio = RadioState.poweredOn
        var inRange: [RadioDevice] = [FakeCentral.device]
        var systemConnected: [RadioDevice] = []
        var known: Set<UUID> = []
        /// Connected since before the app was started again.
        var restored: Set<UUID>?
        var characteristics: Set<StrapCharacteristic> = [
            .channelControl, .channelData, .historyData, .heartRateMeasurement, .heartRateControl,
            .firmwareRevision,
        ]
        /// Calls that get no answer.
        var ignored: Set<Call> = []
        var connectFailure: String?
        var operationFailure: String?
        var canWrite = true
        var needResponse: Set<StrapCharacteristic> = [.heartRateControl]
        /// Writes with response that get no answer.
        var holdsWrites = false

        var calls: [Call] = []
        var isConnected = false
        var handler: (@Sendable (RadioEvent) -> Void)?
        var queue: DispatchSerialQueue?
    }

    static let device = RadioDevice(id: UUID(), name: "Amazfit Helio Strap")

    let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let strap: SimulatedStrap?
    private let commands: AsyncStream<@Sendable () async -> Void>.Continuation

    init(strap: SimulatedStrap? = nil) {
        self.strap = strap
        let (stream, continuation) = AsyncStream<@Sendable () async -> Void>.makeStream()
        commands = continuation
        Task { for await command in stream { await command() } }
    }

    deinit { commands.finish() }

    var make: MakeRadioCentral {
        { queue, handler in
            self.set {
                $0.queue = queue
                $0.handler = handler
            }
            if let restored = self.get({ $0.restored }) { self.send(.restored(connected: restored)) }
            self.send(.state(self.get { $0.radio }))
            return self
        }
    }

    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    func get<Value: Sendable>(_ value: @Sendable (State) -> Value) -> Value { state.withLock { value($0) } }
    var calls: [Call] { self.get { $0.calls } }
    func count(_ call: Call) -> Int { calls.filter { $0 == call }.count }

    func send(_ event: RadioEvent) {
        let (queue, handler) = state.withLock { ($0.queue, $0.handler) }
        guard let queue, let handler else { return }
        queue.async { handler(event) }
    }

    func setRadio(_ radio: RadioState) {
        set {
            $0.radio = radio
            if radio != .poweredOn { $0.isConnected = false }
        }
        send(.state(radio))
    }

    func dropLink() {
        set { $0.isConnected = false }
        send(.disconnected(Self.device.id, failure: "CBErrorDomain 7"))
    }

    /// True when the call should be answered.
    private func record(_ call: Call) -> Bool {
        state.withLock {
            $0.calls.append(call)
            return !$0.ignored.contains(call)
        }
    }

    // MARK: - RadioCentral

    func startScan() {
        guard record(.scan) else { return }
        for device in get({ $0.inRange }) { send(.found(device, signal: -60)) }
    }

    func stopScan() { _ = record(.stopScan) }
    func systemConnectedDevices() -> [RadioDevice] { get { $0.systemConnected } }
    func canConnect(to id: UUID) -> Bool { get { $0.known.contains(id) } }

    func connect(to id: UUID) {
        guard record(.connect) else { return }
        if let failure = get({ $0.connectFailure }) { return send(.failedToConnect(id, failure: failure)) }
        set { $0.isConnected = true }
        guard let strap else { return send(.connected(id)) }
        commands.yield { [weak self] in
            guard let notifications = try? await strap.connect() else { return }
            self?.send(.connected(id))
            Task { [weak self] in
                do {
                    for try await one in notifications {
                        self?.send(.value(one.characteristic, one.value, failure: nil))
                    }
                } catch {}
                if self?.get({ $0.isConnected }) == true { self?.dropLink() }
            }
        }
    }

    func cancelConnection(to id: UUID) {
        guard record(.cancel) else { return }
        let wasConnected = state.withLock { state in
            defer { state.isConnected = false }
            return state.isConnected
        }
        if wasConnected { send(.disconnected(id, failure: nil)) }
        if let strap { commands.yield { await strap.disconnect() } }
    }

    func discoverCharacteristics() {
        if record(.discover) { send(.characteristics(get { $0.characteristics }, failure: nil)) }
    }

    func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic) {
        guard record(.subscribe(characteristic, enabled)) else { return }
        send(.notificationsChanged(characteristic, failure: get { $0.operationFailure }))
    }

    func read(_ characteristic: StrapCharacteristic) {
        guard record(.read) else { return }
        send(.value(characteristic, Array("3.25.0.3".utf8), failure: get { $0.operationFailure }))
    }

    func needsResponse(_ characteristic: StrapCharacteristic) -> Bool {
        get { $0.needResponse.contains(characteristic) }
    }

    var canWriteWithoutResponse: Bool { self.get { $0.canWrite } }
    var maximumWriteLength: Int { 244 }

    func write(_ value: [UInt8], to characteristic: StrapCharacteristic, withResponse: Bool) {
        _ = record(.write(value, withResponse: withResponse))
        if let strap { commands.yield { try? await strap.write(value, to: characteristic) } }
        if withResponse, !get({ $0.holdsWrites }) {
            send(.wrote(characteristic, failure: get { $0.operationFailure }))
        }
    }
}

/// `StrapMemory` without `UserDefaults`.
final class FakeMemory: Sendable {
    private let stored: OSAllocatedUnfairLock<UUID?>
    init(_ id: UUID? = nil) { stored = OSAllocatedUnfairLock(initialState: id) }
    var id: UUID? { stored.withLock { $0 } }
    var memory: StrapMemory {
        StrapMemory(load: { self.id }, save: { id in self.stored.withLock { $0 = id } })
    }
}
