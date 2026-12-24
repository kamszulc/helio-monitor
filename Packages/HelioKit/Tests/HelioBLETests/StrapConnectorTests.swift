import Foundation
import HelioProtocol
import HelioTestSupport
import Testing
import os

@testable import HelioBLE

/// The whole way: connector, session, transport, fake radio, simulated strap.
@Suite(.timeLimit(.minutes(1))) struct StrapConnectorTests {
    private let key: AuthKey
    private let strap: SimulatedStrap
    private let central: FakeCentral
    private let clock = ManualClock()
    private let journal = ConnectionLog()
    private let memory = FakeMemory()
    private let transport: BluetoothTransport

    init() throws {
        key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        strap = SimulatedStrap(authKey: key)
        central = FakeCentral(strap: strap)
        transport = BluetoothTransport(
            memory: memory.memory, clock: clock, log: { [journal] in journal.append($0) }, makeCentral: central.make)
    }

    private func connector(key: AuthKey? = nil) -> StrapConnector {
        StrapConnector(transport: transport, authKey: key ?? self.key, clock: clock) { [journal] in
            journal.append($0)
        }
    }

    private func expire(_ duration: Duration) async {
        #expect(await eventually { clock.isSleeping(for: duration) })
        clock.advance(by: duration)
    }

    @Test func pausesGrow() {
        let policy = StrapConnector.RetryPolicy()
        #expect([1, 2, 3, 8, 9, 5_000].map(policy.pause) == [2, 4, 8, 256, 300, 300].map { Duration.seconds($0) })
    }

    @Test func pausesInTheBackgroundStayShortUntilManyFailures() {
        let policy = StrapConnector.RetryPolicy.background
        #expect([1, 2, 3, 4, 10, 11].map(policy.pause) == [2, 4, 8, 8, 8, 300].map { Duration.seconds($0) })
    }

    /// Out of range for hours and back, with the app suspended meanwhile: the connection has to stay pending.
    @Test func waitsForTheRememberedStrapToComeBack() async throws {
        memory.memory.save(FakeCentral.device.id)
        central.set {
            $0.known = [FakeCentral.device.id]
            $0.ignored = [.connect]
        }
        let transport = BluetoothTransport(
            memory: memory.memory, waitsForRememberedStrap: true, clock: clock, log: { _ in },
            makeCentral: central.make)
        var timeouts = StrapSession.Timeouts()
        timeouts.connect = nil
        let connector = StrapConnector(
            transport: transport, authKey: key, policy: .background, sessionTimeouts: timeouts, clock: clock)
        let isDone = OSAllocatedUnfairLock(initialState: false)
        let running = Task { try await connector.run { _ in isDone.withLock { $0 = true } } }
        await expire(.seconds(15))
        #expect(await eventually { await transport.status == .notFound })
        clock.advance(by: .seconds(8 * 3600))
        #expect(central.count(.connect) == 1)
        #expect(central.count(.cancel) == 0)

        central.set { $0.ignored = [] }
        // The answer to the only request, hours later.
        central.connect(to: FakeCentral.device.id)
        try await running.value
        #expect(isDone.withLock { $0 })
    }

    @Test func runsWorkAndDisconnects() async throws {
        let level = OSAllocatedUnfairLock<Int?>(initialState: nil)
        try await connector().run { session in
            let battery = try await session.readBattery()
            #expect(try await session.readFirmwareVersion() == "3.25.0.3")
            level.withLock { $0 = battery.level }
        }
        #expect(level.withLock { $0 } == 77)
        #expect(memory.id == FakeCentral.device.id)
        #expect(await transport.status == .disconnected)
        // The log tells the story without the key.
        let log = journal.entries.map(\.text)
        #expect(log.contains("authenticated"))
        let keyHex = key.bytes.map { String(format: "%02x", $0) }.joined()
        #expect(log.allSatisfy { !$0.lowercased().contains(keyHex) })
    }

    @Test func connectsAgainAfterALostLink() async throws {
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let running = Task {
            try await connector().run { session in
                let start = starts.withLock {
                    $0 += 1
                    return $0
                }
                // Does not talk to the strap, so only the connector can notice the lost link.
                if start < 3 { try await Task.sleep(for: .seconds(3_600)) }
            }
        }
        #expect(await eventually { starts.withLock { $0 } == 1 })
        central.dropLink()
        await expire(.seconds(2))
        #expect(await eventually { starts.withLock { $0 } == 2 })
        // It broke again at once, so the pause is longer.
        central.dropLink()
        await expire(.seconds(4))
        try await running.value
        #expect(starts.withLock { $0 } == 3)
    }

    @Test func pausesStartAnewAfterAStableConnection() async throws {
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let running = Task {
            try await connector().run { _ in
                starts.withLock { $0 += 1 }
                try await Task.sleep(for: .seconds(3_600))
            }
        }
        #expect(await eventually { starts.withLock { $0 } == 1 })
        central.dropLink()
        await expire(.seconds(2))
        #expect(await eventually { starts.withLock { $0 } == 2 })
        clock.advance(by: .seconds(60))
        central.dropLink()
        await expire(.seconds(2))
        #expect(await eventually { starts.withLock { $0 } == 3 })
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(await transport.status == .disconnected)
    }

    @Test func waitsForBluetoothInsteadOfTrying() async throws {
        central.set { $0.radio = .poweredOff }
        let running = Task { try await connector().run { _ in } }
        #expect(await eventually { journal.entries.contains { $0.text.contains("until Bluetooth is on") } })
        #expect(central.calls.isEmpty)
        central.setRadio(.poweredOn)
        try await running.value
    }

    @Test func triesAgainWhenTheStrapIsNotFound() async throws {
        central.set { $0.inRange = [] }
        let running = Task { try await connector().run { _ in } }
        await expire(.seconds(15))
        #expect(await eventually { clock.isSleeping(for: .seconds(2)) })
        #expect(await transport.status == .notFound)
        central.set { $0.inRange = [FakeCentral.device] }
        clock.advance(by: .seconds(2))
        try await running.value
    }

    @Test func givesUpAfterTheAllowedFailures() async throws {
        central.set { $0.inRange = [] }
        var policy = StrapConnector.RetryPolicy()
        policy.maximumFailures = 2
        let connector = StrapConnector(transport: transport, authKey: key, policy: policy, clock: clock)
        let running = Task { try await connector.run { _ in } }
        await expire(.seconds(15))
        await expire(.seconds(2))
        await expire(.seconds(15))
        await #expect(throws: BluetoothError.notFound) { try await running.value }
        #expect(central.count(.scan) == 2)
    }

    @Test func doesNotRepeatWhatCannotSucceed() async throws {
        let other = try AuthKey(bytes: Array(repeating: 1, count: 16))
        await #expect {
            try await connector(key: other).run { _ in }
        } throws: { error in
            if case StrapError.wrongKey = error { true } else { false }
        }
        #expect(central.count(.connect) == 1)
        // It may be somebody else's strap.
        #expect(memory.id == nil)

        central.setRadio(.unauthorized)
        await #expect(throws: BluetoothError.noPermission) { try await connector().run { _ in } }
    }

    @Test func passesOnErrorsOfTheWork() async throws {
        struct WorkFailed: Error {}
        await #expect(throws: WorkFailed.self) { try await connector().run { _ in throw WorkFailed() } }
        #expect(await transport.status == .disconnected)
    }
}
