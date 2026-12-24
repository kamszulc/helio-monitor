import HelioTestSupport
import Testing

@testable import HelioProtocol

@Suite struct AllowedCommandsTests {
    private func isAllowed(_ endpoint: UInt16, _ payload: [UInt8]) -> Bool {
        (try? AllowedCommands.check(endpoint: endpoint, payload: payload)) != nil
    }

    @Test func allowsTheListFromTheArchitecture() {
        let time = [UInt8](repeating: 1, count: 8)
        let alarm = [UInt8](repeating: 0, count: 10)
        let allowed: [(UInt16, [UInt8])] = [
            (0x0000, [3]), (0x0082, [4, 2, 0, 2] + [UInt8](repeating: 9, count: 48)),
            (0x0082, [5] + [UInt8](repeating: 9, count: 32)), (0x0015, [1]), (0x0015, [4]), (0x0029, [3]),
            (0x0047, [5] + [UInt8](repeating: 0, count: 11)), (0x001D, [4, 0]), (0x001D, [4, 1]), (0x001D, [4, 2]),
            (0x0048, [3, 0]), (0x0048, [3, 1]), (0x0016, [3]), (0x0016, [5, 0]), (0x0016, [5, 1]),
            (0x004B, [0]), (0x004B, [1, 37] + time), (0x004B, [1, 37] + time + [1]), (0x004B, [2]), (0x004B, [3, 1]),
            (0x000F, [1]), (0x000F, [9]), (0x000F, [3, 1] + alarm), (0x000F, [7, 1] + alarm), (0x000F, [5, 1, 4]),
        ]
        for (endpoint, payload) in allowed { #expect(isAllowed(endpoint, payload), "\(endpoint) \(payload)") }
    }

    @Test func rejectsEverythingElse() {
        let alarm = [UInt8](repeating: 0, count: 10)
        let rejected: [(UInt16, [UInt8])] = [
            // Firmware, settings (restart, factory reset), file transfer, user info, vibration.
            (0x000C, [1]), (0x000A, [3]), (0x000D, [1]), (0x0017, [1]), (0x0018, [1]), (0x001A, [3]),
            // Pairing and unbinding share the endpoint with authentication.
            (0x0082, [0]), (0x0082, [6]), (0x0082, [7] + [UInt8](repeating: 9, count: 32)), (0x0082, [8]),
            (0x0082, [4]), (0x0082, [5]), (0x0082, []),
            // Another history ACK could delete data from the strap.
            (0x004B, [3]), (0x004B, [3, 0]), (0x004B, [3, 9]), (0x004B, [4]), (0x004B, [1]),
            (0x001D, [1]), (0x0029, []), (0x0029, [3, 0]), (0x0047, [5]), (0x0047, [7]), (0x1234, [3]),
            // Clearing all alarms, and anything but one whole alarm.
            (0x000F, [0x0B]), (0x000F, [0x0B, 1]), (0x000F, [1, 0]), (0x000F, [9, 0]), (0x000F, [3]), (0x000F, [5]),
            (0x000F, [3, 1] + alarm.dropLast()), (0x000F, [3, 1] + alarm + [0]), (0x000F, [3, 2] + alarm),
            (0x000F, [7, 0]), (0x000F, [7, 2] + alarm + alarm), (0x000F, [5, 1]), (0x000F, [5, 2, 1, 2]),
            (0x000F, [5, 0, 1]), (0x000F, [0x0D]), (0x000F, []),
        ]
        for (endpoint, payload) in rejected { #expect(!isAllowed(endpoint, payload), "\(endpoint) \(payload)") }
    }

    @Test func rawWritesAreLimitedToo() {
        func isAllowed(_ value: [UInt8], _ characteristic: StrapCharacteristic) -> Bool {
            (try? AllowedCommands.checkRaw(value, to: characteristic)) != nil
        }
        #expect(isAllowed([1], .channelControl))
        #expect(!isAllowed([2], .channelControl))
        #expect(isAllowed([4, 0, 1, 1, 0], .channelData))
        #expect(!isAllowed([1], .channelData))
        for value: [UInt8] in [[0x15, 1, 1], [0x15, 1, 0], [0x16]] { #expect(isAllowed(value, .heartRateControl)) }
        #expect(!isAllowed([0x15, 2, 1], .heartRateControl))
        #expect(!isAllowed([1], .historyData))
        #expect(!isAllowed([1], .firmwareRevision))
    }

    @Test func aForbiddenCommandNeverReachesTheStrap() async throws {
        let key = try AuthKey(bytes: (0..<16).map { $0 })
        // The strap would accept it: the endpoint is on its list.
        let strap = SimulatedStrap(
            authKey: key, services: SimulatedStrap.defaultServices.merging([0x000A: false]) { $1 })
        let session = StrapSession(transport: strap, authKey: key)
        try await session.connect()
        let before = await strap.received
        await #expect(throws: StrapError.commandNotAllowed) { try await session.send(0x000A, [3]) }
        await #expect(throws: StrapError.commandNotAllowed) {
            try await session.request(0x0082, [7]) { _ in true }
        }
        await #expect(throws: StrapError.commandNotAllowed) { try await session.writeHeartRateControl([0x15, 2, 1]) }
        #expect(await strap.received == before)
        #expect(await strap.heartRateControlWrites.isEmpty)
        // The session still works.
        #expect(try await session.readBattery().level == 77)
    }
}
