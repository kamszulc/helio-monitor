import Foundation
import HelioProtocol
import HelioTestSupport
import Testing

@testable import HelioBLE

@Suite(.timeLimit(.minutes(1))) struct BluetoothTransportTests {
    private let central = FakeCentral()
    private let clock = ManualClock()
    private let journal = ConnectionLog()
    private let memory: FakeMemory
    private let transport: BluetoothTransport
    private let timeouts: BluetoothTransport.Timeouts

    init() {
        // Different values, so a test can tell which one is being waited for.
        var timeouts = BluetoothTransport.Timeouts()
        timeouts.search = .seconds(15)
        timeouts.connect = .seconds(9)
        timeouts.discovery = .seconds(8)
        timeouts.operation = .seconds(7)
        timeouts.disconnect = .seconds(3)
        self.timeouts = timeouts
        memory = FakeMemory()
        transport = BluetoothTransport(
            memory: memory.memory, timeouts: timeouts, clock: clock, log: { [journal] in journal.append($0) },
            makeCentral: central.make)
    }

    private func expire(_ duration: Duration) async {
        #expect(await eventually { clock.isSleeping(for: duration) })
        clock.advance(by: duration)
    }

    private func waitFor(_ call: FakeCentral.Call, count: Int = 1) async {
        #expect(await eventually { central.count(call) >= count })
    }

    // MARK: - Started again by the system

    @Test func replacesALinkLeftByAnEarlierLaunch() async throws {
        let id = FakeCentral.device.id
        memory.memory.save(id)
        central.set {
            $0.known = [id]
            $0.isConnected = true
            $0.restored = [id]
        }
        _ = try await transport.connect()
        // The old link ends before the new one starts.
        #expect(central.calls.prefix(2) == [.cancel, .connect])
        #expect(await transport.status == .connected)
    }

    // MARK: - Scanning only

    @Test func scanListsStrapsWithoutConnecting() async throws {
        var strap = FakeCentral.device
        strap.advertisesMainService = true
        let unnamed = RadioDevice(id: strap.id, name: nil)
        central.set { [strap] in
            $0.inRange = [
                unnamed, RadioDevice(id: UUID(), name: "Mi Smart Band 6", advertisesMainService: true), strap,
            ]
        }
        memory.memory.save(strap.id)
        let scan = Task { try await transport.scan(for: .seconds(20)) }
        await waitFor(.scan)
        await expire(.seconds(20))
        let found = try await scan.value
        #expect(found.count == 1)
        #expect(found.first?.advertisements == 2)
        #expect(found.first?.signal == -60)
        #expect(found.first?.advertisesMainService == true)
        #expect(found.first?.isRemembered == true)
        #expect(found.first?.isConnectedToSystem == false)
        #expect(central.count(.stopScan) == 1)
        #expect(central.count(.connect) == 0)
        #expect(await transport.status == .disconnected)
        // Scanning does not get in the way of a connection.
        _ = try await transport.connect()
    }

    @Test func scanFindsAStrapTheSystemHolds() async throws {
        central.set {
            $0.inRange = []
            $0.systemConnected = [FakeCentral.device]
        }
        let scan = Task { try await transport.scan(for: .seconds(20)) }
        await expire(.seconds(20))
        let found = try await scan.value
        #expect(found.map(\.isConnectedToSystem) == [true])
        #expect(found.first?.advertisements == 0)
    }

    @Test func scanSaysWhenThereIsNoPermission() async {
        central.set { $0.radio = .unauthorized }
        await #expect(throws: BluetoothError.noPermission) { try await transport.scan(for: .seconds(20)) }
        #expect(central.calls.isEmpty)
    }

    // MARK: - Finding and connecting

    @Test func scansConnectsAndSubscribes() async throws {
        central.set {
            $0.inRange = [
                RadioDevice(id: UUID(), name: nil), RadioDevice(id: UUID(), name: "Mi Smart Band 6"),
                FakeCentral.device,
            ]
        }
        #expect(await transport.status == .disconnected)
        _ = try await transport.connect()
        #expect(await transport.status == .connected)
        #expect(await transport.maximumWriteLength == 244)
        #expect(
            central.calls == [
                .scan, .stopScan, .connect, .discover, .subscribe(.channelControl, true),
                .subscribe(.channelData, true),
            ])
        #expect(memory.id == nil)
        await transport.rememberStrap()
        #expect(memory.id == FakeCentral.device.id)
        await transport.forgetStrap()
        #expect(memory.id == nil)
    }

    @Test func usesTheDeviceTheSystemIsConnectedTo() async throws {
        central.set { $0.systemConnected = [RadioDevice(id: UUID(), name: "Amazfit GTR 4"), FakeCentral.device] }
        _ = try await transport.connect()
        #expect(central.count(.scan) == 0)
        #expect(await transport.status == .connected)
    }

    @Test func connectsToTheRememberedStrapWithoutScanning() async throws {
        memory.memory.save(FakeCentral.device.id)
        central.set { $0.known = [FakeCentral.device.id] }
        _ = try await transport.connect()
        #expect(central.count(.scan) == 0)
    }

    @Test func scansWhenTheSystemForgotTheRememberedStrap() async throws {
        memory.memory.save(UUID())
        _ = try await transport.connect()
        #expect(central.count(.scan) == 1)
    }

    @Test func strapNotFound() async throws {
        central.set { $0.inRange = [] }
        let connected = Task { try await transport.connect() }
        await waitFor(.scan)
        #expect(await transport.status == .searching)
        await expire(timeouts.search)
        await #expect(throws: BluetoothError.notFound) { try await connected.value }
        #expect(await transport.status == .notFound)
        #expect(central.count(.stopScan) == 1)
        // The session always disconnects after an error; the reason must stay on screen.
        await transport.disconnect()
        #expect(await transport.status == .notFound)
    }

    @Test func rememberedStrapThatDoesNotAnswerIsNotFound() async throws {
        memory.memory.save(FakeCentral.device.id)
        central.set {
            $0.known = [FakeCentral.device.id]
            $0.ignored = [.connect]
        }
        let connected = Task { try await transport.connect() }
        await expire(timeouts.search)
        await #expect(throws: BluetoothError.notFound) { try await connected.value }
        #expect(central.count(.cancel) == 1)
    }

    @Test func strapThatDoesNotLetUsInIsBusy() async throws {
        central.set { $0.connectFailure = "CBErrorDomain 11" }
        await #expect(throws: BluetoothError.busy) { try await transport.connect() }
        #expect(await transport.status == .busy)

        central.set {
            $0.connectFailure = nil
            $0.ignored = [.connect]
        }
        let second = Task { try await transport.connect() }
        await expire(timeouts.connect)
        await #expect(throws: BluetoothError.busy) { try await second.value }

        central.set { $0.ignored = [.discover] }
        let third = Task { try await transport.connect() }
        await waitFor(.discover)
        #expect(await transport.status == .connecting)
        central.dropLink()
        await #expect(throws: BluetoothError.busy) { try await third.value }

        central.set { $0.ignored = [.subscribe(.channelData, true)] }
        let fourth = Task { try await transport.connect() }
        await expire(timeouts.operation)
        await #expect(throws: BluetoothError.busy) { try await fourth.value }

        central.set { $0.ignored = [] }
        _ = try await transport.connect()
        #expect(await transport.status == .connected)
    }

    @Test func deviceWithoutTheChannel() async throws {
        central.set { $0.characteristics = [.firmwareRevision] }
        await #expect(throws: BluetoothError.unexpectedDevice) { try await transport.connect() }
        #expect(central.count(.cancel) == 1)
    }

    // MARK: - Bluetooth state and permission

    @Test(arguments: [
        (RadioState.poweredOff, BluetoothError.bluetoothOff, BluetoothStatus.bluetoothOff),
        (.unauthorized, .noPermission, .noPermission), (.unsupported, .unsupported, .unsupported),
    ])
    func radioNotAvailable(_ radio: RadioState, _ error: BluetoothError, _ status: BluetoothStatus) async throws {
        central.set { $0.radio = radio }
        await #expect(throws: error) { try await transport.connect() }
        #expect(await transport.status == status)
        #expect(central.calls.isEmpty)
        // Also when the state is known already.
        await #expect(throws: error) { try await transport.connect() }

        central.setRadio(.poweredOn)
        if status != .unsupported { #expect(await eventually { await transport.status == .disconnected }) }
        _ = try await transport.connect()
        #expect(await transport.status == .connected)
    }

    @Test func waitsForTheAnswerToThePermissionQuestion() async throws {
        central.set { $0.radio = .unknown }
        let connected = Task { try await transport.connect() }
        #expect(await eventually { journal.entries.contains { $0.text.contains("state: unknown") } })
        #expect(central.calls.isEmpty)
        central.setRadio(.poweredOn)
        _ = try await connected.value
    }

    @Test(arguments: [
        (RadioState.poweredOff, BluetoothError.bluetoothOff, BluetoothStatus.bluetoothOff),
        (.unauthorized, .noPermission, .noPermission),
    ])
    func radioLostWhileConnected(_ radio: RadioState, _ error: BluetoothError, _ status: BluetoothStatus) async throws {
        let notifications = try await transport.connect()
        central.set { $0.canWrite = false }
        let write = Task { try await transport.write([1], to: .channelControl) }
        #expect(await eventually { clock.isSleeping(for: timeouts.operation) })
        central.setRadio(radio)
        await #expect(throws: error) { try await write.value }
        await #expect(throws: error) { for try await _ in notifications {} }
        #expect(await transport.status == status)
        await #expect(throws: StrapError.connectionLost) { try await transport.write([1], to: .channelControl) }
    }

    @Test func radioLostWhileSearching() async throws {
        central.set { $0.inRange = [] }
        let connected = Task { try await transport.connect() }
        await waitFor(.scan)
        central.setRadio(.poweredOff)
        await #expect(throws: BluetoothError.bluetoothOff) { try await connected.value }
    }

    @Test func statusesStartWithTheCurrentOneAndEndWithTheNewest() async throws {
        var statuses = await transport.statuses().makeAsyncIterator()
        #expect(await statuses.next() == .disconnected)
        _ = try await transport.connect()
        #expect(await statuses.next() == .connected)
    }

    // MARK: - End of the link

    @Test func lostLinkEndsTheStreamAndWaitingCalls() async throws {
        let notifications = try await transport.connect()
        central.set { $0.ignored = [.read] }
        let value = Task { try await transport.read(.firmwareRevision) }
        await waitFor(.read)
        central.dropLink()
        await #expect(throws: StrapError.connectionLost) { try await value.value }
        await #expect(throws: StrapError.connectionLost) { for try await _ in notifications {} }
        #expect(await transport.status == .disconnected)
    }

    @Test func deliberateDisconnectEndsTheStreamWithoutError() async throws {
        let notifications = try await transport.connect()
        await transport.disconnect()
        await transport.disconnect()
        for try await _ in notifications {}
        #expect(central.count(.cancel) == 1)
        #expect(await transport.status == .disconnected)
    }

    @Test func newLinkWaitsUntilTheOldOneIsGone() async throws {
        _ = try await transport.connect()
        central.set { $0.ignored = [.cancel] }
        await transport.disconnect()
        let connected = Task { try await transport.connect() }
        #expect(await eventually { clock.isSleeping(for: timeouts.disconnect) })
        #expect(central.count(.connect) == 1)
        central.send(.disconnected(FakeCentral.device.id, failure: nil))
        _ = try await connected.value
        #expect(central.count(.connect) == 2)

        // Without any confirmation it goes on after a while.
        await transport.disconnect()
        let third = Task { try await transport.connect() }
        await expire(timeouts.disconnect)
        _ = try await third.value
        #expect(await transport.status == .connected)
    }

    @Test func cancellingAndDisconnectingAbandonAnAttempt() async throws {
        central.set { $0.ignored = [.connect] }
        let first = Task { try await transport.connect() }
        await waitFor(.connect)
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(central.count(.cancel) == 1)
        #expect(await transport.status == .disconnected)

        let second = Task { try await transport.connect() }
        await waitFor(.connect, count: 2)
        await transport.disconnect()
        await #expect(throws: StrapError.notConnected) { try await second.value }
        #expect(central.count(.cancel) == 2)
    }

    // MARK: - Operations

    @Test func callsWithoutALinkThrow() async throws {
        await #expect(throws: StrapError.connectionLost) { try await transport.write([1], to: .channelControl) }
        await #expect(throws: StrapError.connectionLost) { try await transport.read(.firmwareRevision) }
        await #expect(throws: StrapError.connectionLost) {
            try await transport.setNotifications(true, for: .historyData)
        }
        await transport.disconnect()
    }

    @Test func readsWritesAndNotifications() async throws {
        let notifications = try await transport.connect()
        #expect(try await transport.read(.firmwareRevision) == Array("3.25.0.3".utf8))
        try await transport.setNotifications(true, for: .historyData)
        try await transport.write([1], to: .channelControl)
        try await transport.write([0x16], to: .heartRateControl)
        #expect(
            central.calls.suffix(4) == [
                .read, .subscribe(.historyData, true), .write([1], withResponse: false),
                .write([0x16], withResponse: true),
            ])
        central.send(.value(.historyData, [1, 2], failure: nil))
        central.send(.value(.channelData, [3], failure: nil))
        var iterator = notifications.makeAsyncIterator()
        // The answer to the read is not among them.
        #expect(try await iterator.next() == StrapNotification(characteristic: .historyData, value: [1, 2]))
        #expect(try await iterator.next() == StrapNotification(characteristic: .channelData, value: [3]))
    }

    @Test func writesWaitForSpaceAndKeepTheirOrder() async throws {
        _ = try await transport.connect()
        central.set { $0.canWrite = false }
        let first = Task { try await transport.write([1], to: .channelControl) }
        #expect(await eventually { clock.isSleeping(for: timeouts.operation) })
        clock.advance(by: .seconds(1))
        let second = Task { try await transport.write([2], to: .channelData) }
        #expect(await eventually { clock.isSleeping(for: timeouts.operation) })
        #expect(central.count(.write([1], withResponse: false)) == 0)
        central.set { $0.canWrite = true }
        central.send(.readyToWrite)
        try await first.value
        try await second.value
        #expect(central.calls.suffix(2) == [.write([1], withResponse: false), .write([2], withResponse: false)])
    }

    @Test func cancelledWriteThatWaitsIsNotSent() async throws {
        _ = try await transport.connect()
        central.set { $0.canWrite = false }
        let write = Task { try await transport.write([1], to: .channelControl) }
        #expect(await eventually { clock.isSleeping(for: timeouts.operation) })
        write.cancel()
        await #expect(throws: CancellationError.self) { try await write.value }
        central.set { $0.canWrite = true }
        try await transport.write([2], to: .channelControl)
        #expect(central.calls.last == .write([2], withResponse: false))
        #expect(central.count(.write([1], withResponse: false)) == 0)
    }

    /// Otherwise the late answer would be taken for the end of the second write.
    @Test func nextOperationWaitsForACancelledOne() async throws {
        _ = try await transport.connect()
        central.set { $0.holdsWrites = true }
        let first = Task { try await transport.write([1], to: .heartRateControl) }
        await waitFor(.write([1], withResponse: true))
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }

        clock.advance(by: .seconds(1))
        let second = Task { try await transport.write([2], to: .heartRateControl) }
        #expect(await eventually { clock.isSleeping(for: timeouts.operation) })
        #expect(central.count(.write([2], withResponse: true)) == 0)
        central.send(.wrote(.heartRateControl, failure: nil))
        await waitFor(.write([2], withResponse: true))
        central.send(.wrote(.heartRateControl, failure: nil))
        try await second.value
    }

    @Test func operationWithoutAnAnswerClosesTheLink() async throws {
        let notifications = try await transport.connect()
        central.set { $0.ignored = [.read] }
        let value = Task { try await transport.read(.firmwareRevision) }
        await expire(timeouts.operation)
        await #expect(throws: BluetoothError.operationTimedOut) { try await value.value }
        await #expect(throws: BluetoothError.operationTimedOut) { for try await _ in notifications {} }
        #expect(central.count(.cancel) == 1)
    }

    @Test func refusedOperationLeavesTheLinkOpen() async throws {
        central.set { $0.characteristics.remove(.historyData) }
        _ = try await transport.connect()
        central.set { $0.operationFailure = "CBATTErrorDomain 3" }
        await #expect(throws: BluetoothError.operationFailed(reason: "CBATTErrorDomain 3")) {
            try await transport.write([1], to: .heartRateControl)
        }
        await #expect(throws: BluetoothError.missingCharacteristic(.historyData)) {
            try await transport.setNotifications(true, for: .historyData)
        }
        #expect(await transport.status == .connected)
    }
}
