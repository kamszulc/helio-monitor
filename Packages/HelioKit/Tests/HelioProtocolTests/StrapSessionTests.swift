import Foundation
import HelioTestSupport
import Testing
import os

@testable import HelioProtocol

@Suite(.timeLimit(.minutes(1))) struct StrapSessionTests {
    private let key: AuthKey
    private let clock = ManualClock()
    private let logs = OSAllocatedUnfairLock(initialState: [String]())
    /// Battery encrypted, the rest as on a real strap.
    private let strap: SimulatedStrap

    init() throws {
        key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        strap = SimulatedStrap(
            authKey: key, services: SimulatedStrap.defaultServices.merging([Endpoint.battery: true]) { $1 })
    }

    private func makeSession(key: AuthKey? = nil) -> StrapSession {
        StrapSession(transport: strap, authKey: key ?? self.key, clock: clock) { [logs] line in
            logs.withLock { $0.append(line) }
        }
    }

    private func connected() async throws -> StrapSession {
        let session = makeSession()
        try await session.connect()
        return session
    }

    /// Moves the clock once `duration` is being waited for, so the timeout is known to have started.
    private func expire(_ duration: Duration) async {
        #expect(await eventually { clock.isSleeping(for: duration) })
        clock.advance(by: duration)
    }

    // MARK: Port of ChannelSessionTest.kt

    @Test func fullHandshakeThenEncryptedRequest() async throws {
        let session = try await connected()
        #expect(await session.isReady)
        #expect(await session.version?.version == 2)
        #expect(await session.services.requiresEncryption(Endpoint.battery))
        #expect(try await session.readBattery() == BatteryInfo(level: 77, isCharging: false))
        #expect(await strap.received(on: Endpoint.battery).map(\.wasEncrypted) == [true])
        // Everything before and during authentication is plain.
        #expect(await strap.received.dropLast().allSatisfy { !$0.wasEncrypted })
        // The strap's multi-chunk replies were acknowledged.
        #expect(await !strap.phoneAcks.isEmpty)
        #expect(await strap.phoneAcks.allSatisfy { ChannelAck(packet: $0)?.status == .success })
    }

    @Test func encryptedMessagesAskForAndGetAnAck() async throws {
        let session = try await connected()
        try await session.send(Endpoint.battery, BatteryInfo.request, wantsAck: false)
        #expect(await strap.received(on: Endpoint.battery).map(\.askedForAck) == [true])
        #expect(logs.withLock { $0.allSatisfy { !$0.contains("ACK") } })
    }

    @Test func encryptedMessageReportedLostIsSentAgain() async throws {
        let session = try await connected()
        await strap.inject(.ackStatus(AckStatus.packetLost.rawValue), at: .battery)
        #expect(try await session.readBattery().level == 77)
        #expect(await strap.received(on: Endpoint.battery).count == 2)
    }

    @Test func answersPingWithPongWithoutAckRequest() async throws {
        let session = try await connected()
        let before = await strap.received(on: Endpoint.connection).count
        try await strap.push(endpoint: Endpoint.connection, payload: [0x03])
        #expect(await eventually { await strap.received(on: Endpoint.connection).count > before })
        let pong = try #require(await strap.received(on: Endpoint.connection).last)
        #expect(pong.payload == [0x04])
        #expect(!pong.askedForAck)
        #expect(await session.isReady)
    }

    @Test func wrongKeyFailsWithStatus() async throws {
        let session = makeSession(key: try AuthKey(bytes: [UInt8](repeating: 0, count: 16)))
        await #expect(throws: StrapError.wrongKey(.keyMismatch)) { try await session.connect() }
        #expect(await !strap.isConnected)
        #expect(await !session.isReady)
    }

    @Test func unboundStrapIsAWrongKey() async throws {
        await strap.configure { $0.authKey = nil }
        await #expect(throws: StrapError.wrongKey(.keyNotFound)) { try await makeSession().connect() }
        #expect(await !strap.isConnected)
    }

    // MARK: Silence (ChannelSessionTimeoutTest.kt and more)

    @Test(arguments: [
        (SimulatedStrap.Step.connect, Duration.seconds(45), StrapError.timeout(.connecting)),
        (.versionQuery, .seconds(5), .timeout(.versionQuery)),
        (.services, .seconds(5), .timeout(.request(endpoint: 0x0000))),
        (.keyExchange, .seconds(15), .timeout(.request(endpoint: 0x0082))),
        (.proof, .seconds(15), .timeout(.request(endpoint: 0x0082))),
    ])
    func silenceWhileConnectingEndsInATimeout(
        step: SimulatedStrap.Step, limit: Duration, error: StrapError
    ) async throws {
        await strap.inject(.silence, at: step)
        let session = makeSession()
        let result = Task { try await session.connect() }
        // Other steps have the same limit, so first make sure this one was reached.
        #expect(await eventually { await !strap.hasPlannedFaults })
        await expire(limit)
        await #expect(throws: error) { try await result.value }
        #expect(await !strap.isConnected)
        #expect(await !session.isReady)
    }

    @Test func aRequestWithoutAReplyEndsInATimeoutAndTheSessionGoesOn() async throws {
        let session = try await connected()
        await strap.inject(.silence, at: .battery)
        let result = Task { try await session.readBattery() }
        await expire(.seconds(10))
        await #expect(throws: StrapError.timeout(.request(endpoint: Endpoint.battery))) { try await result.value }
        #expect(try await session.readBattery().level == 77)
    }

    @Test func missingMTUReplyIsNotAnError() async throws {
        await strap.inject(.silence, at: .mtuQuery)
        let session = makeSession()
        let result = Task { try await session.connect() }
        await expire(.seconds(10))
        try await result.value
        #expect(await session.payloadMTU == 20)
        #expect(await session.isReady)
    }

    @Test func aMissingAckIsAwaitedOnlyOnce() async throws {
        let session = try await connected()
        await strap.inject(.noAck, at: .battery)
        await strap.inject(.noAck, at: .battery)
        let first = Task { try await session.readBattery() }
        await expire(.seconds(2))
        #expect(try await first.value.level == 77)
        // The clock stands still, so waiting again would hang here.
        #expect(try await session.readBattery().level == 77)
        #expect(await strap.received(on: Endpoint.battery).count == 2)
    }

    // MARK: Lost link

    @Test(arguments: [
        SimulatedStrap.Step.connect, .versionQuery, .services, .keyExchange, .proof, .mtuQuery,
    ])
    func lostLinkWhileConnecting(step: SimulatedStrap.Step) async throws {
        await strap.inject(.disconnect, at: step)
        let session = makeSession()
        await #expect(throws: StrapError.connectionLost) { try await session.connect() }
        #expect(await !session.isReady)
        // A new session on the same transport starts from scratch.
        #expect(try await connected().readBattery().level == 77)
        #expect(await strap.connectionCount == 2)
    }

    @Test(arguments: [SimulatedStrap.Step.battery, .setTime])
    func lostLinkDuringARequest(step: SimulatedStrap.Step) async throws {
        let session = try await connected()
        await strap.inject(.disconnect, at: step)
        await #expect(throws: StrapError.connectionLost) {
            if step == .battery { _ = try await session.readBattery() } else { try await session.setTime() }
        }
        await #expect(throws: StrapError.connectionLost) { try await session.readBattery() }
        #expect(await !session.isReady)
    }

    @Test func openStreamsLearnThatTheLinkIsLost() async throws {
        struct BluetoothOff: Error {}
        let session = try await connected()
        let pushes = await session.messages(on: Endpoint.heartRate)
        let closed = Task { try await session.waitUntilClosed() }
        try await strap.push(endpoint: Endpoint.heartRate, payload: [5, 60, 0])
        #expect(await eventually { await !strap.phoneAcks.isEmpty })
        await strap.dropConnection(error: BluetoothOff())
        var seen: [[UInt8]] = []
        await #expect(throws: BluetoothOff.self) { for try await push in pushes { seen.append(push) } }
        #expect(seen == [[5, 60, 0]])
        // Either still listening and given the reason, or called after the link had already gone.
        await #expect(throws: (any Error).self) { try await closed.value }
    }

    // MARK: Disconnecting and cancelling

    @Test func disconnectEndsStreamsNormallyAndRequestsWithAnError() async throws {
        let session = try await connected()
        let pushes = await session.messages(on: Endpoint.heartRate)
        await strap.inject(.silence, at: .battery)
        let request = Task { try await session.readBattery() }
        #expect(await eventually { await !strap.received(on: Endpoint.battery).isEmpty })
        await session.disconnect()
        await #expect(throws: StrapError.notConnected) { try await request.value }
        for try await _ in pushes { Issue.record("nothing was pushed") }
        #expect(await !strap.isConnected)
        await #expect(throws: StrapError.notConnected) { try await session.readBattery() }
        await #expect(throws: StrapError.sessionAlreadyUsed) { try await session.connect() }
    }

    @Test(arguments: [SimulatedStrap.Step.connect, .versionQuery, .services, .keyExchange, .proof, .mtuQuery])
    func cancellingConnectClosesTheLink(step: SimulatedStrap.Step) async throws {
        await strap.inject(.silence, at: step)
        let session = makeSession()
        let task = Task { try await session.connect() }
        #expect(await eventually { await !strap.hasPlannedFaults })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await !strap.isConnected)
    }

    @Test func aCancelledRequestLeavesTheSessionUsable() async throws {
        let session = try await connected()
        await strap.inject(.silence, at: .battery)
        let task = Task { try await session.readBattery() }
        #expect(await eventually { await !strap.received(on: Endpoint.battery).isEmpty })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await session.readBattery().level == 77)
    }

    @Test func nothingWorksBeforeConnecting() async throws {
        let session = makeSession()
        await #expect(throws: StrapError.notConnected) { try await session.readBattery() }
        await #expect(throws: StrapError.notConnected) { try await session.readFirmwareVersion() }
        #expect(await strap.received.isEmpty)
    }

    // MARK: Services

    @Test func readsFirmware() async throws {
        let session = try await connected()
        #expect(try await session.readFirmwareVersion() == "3.25.0.3")
        await strap.configure { $0.firmware = Array("3.27.0.1".utf8) + [0, 0] }
        #expect(try await session.readFirmwareVersion() == "3.27.0.1")
        for unreadable: [UInt8] in [[], [0, 0], [0xFF, 0xFE]] {
            await strap.configure { $0.firmware = unreadable }
            #expect(try await session.readFirmwareVersion() == nil)
        }
    }

    @Test func setsTime() async throws {
        let session = try await connected()
        let date = Date(timeIntervalSince1970: 1_792_135_815)
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        try await session.setTime(date, timeZone: zone)
        #expect(await strap.received(on: Endpoint.time).map(\.payload) == [TimeSync.setRequest(date, timeZone: zone)])
        await strap.inject(.reply([[6, 4]]), at: .setTime)
        await #expect(throws: StrapError.rejected(endpoint: Endpoint.time, status: 4)) { try await session.setTime() }
    }

    @Test func usesTheReportedPayloadSizeWithinTheLinksLimit() async throws {
        await strap.configure { $0.reportedPayloadMTU = 100 }
        let session = try await connected()
        #expect(await session.payloadMTU == 100)
        // Before the report chunks had 20 bytes.
        #expect(await strap.longestControlWrite == 20)
        try await session.setTime()
        #expect(await strap.longestControlWrite == 23)
        // The strap may change it later; an impossible size is ignored.
        try await strap.push(endpoint: Endpoint.connection, payload: [2, 50, 0])
        try await strap.push(endpoint: Endpoint.connection, payload: [2, 5, 0])
        #expect(await eventually { await session.payloadMTU == 50 })
    }

    @Test func aSmallLinkLimitWins() async throws {
        await strap.configure {
            $0.reportedPayloadMTU = 200
            $0.maximumWriteLength = 20
        }
        let session = try await connected()
        try await session.setTime()
        #expect(await strap.longestControlWrite == 20)
    }

    @Test func endpointsMissingOnTheStrapFailAtOnce() async throws {
        await strap.configure { $0.services[Endpoint.battery] = nil }
        let session = try await connected()
        await #expect(throws: StrapError.endpointUnavailable(Endpoint.battery)) { try await session.readBattery() }
        #expect(await strap.received(on: Endpoint.battery).isEmpty)
        // The strap adds it later.
        await strap.configure { $0.services[Endpoint.battery] = true }
        try await strap.push(endpoint: Endpoint.services, payload: [5, 1, 0x29, 0, 1])
        #expect(await eventually { await session.supports(Endpoint.battery) })
        #expect(try await session.readBattery().level == 77)
    }

    // MARK: Damaged and hostile data

    @Test(
        arguments: [
            ([2, 1], ChannelError.unsupportedVersion(1)), ([2, 2], .encryptionNotReported),
            ([2], .malformedVersionReply),
        ] as [([UInt8], ChannelError)])
    func unsupportedChannelIsRefused(reply: [UInt8], error: ChannelError) async throws {
        await strap.inject(.reply([reply]), at: .versionQuery)
        await #expect(throws: error) { try await makeSession().connect() }
        #expect(await !strap.isConnected)
    }

    @Test func malformedRepliesWhileConnectingAreErrors() async throws {
        await strap.inject(.reply([[4, 9, 0, 1]]), at: .services)
        await #expect(throws: StrapError.malformedReply(endpoint: 0x0000)) { try await makeSession().connect() }
        await strap.inject(.reply([[0x10, 4, 1, 2, 3]]), at: .keyExchange)
        await #expect(throws: StrapError.malformedReply(endpoint: 0x0082)) { try await makeSession().connect() }
        await strap.inject(.reply([[0x10, 5, 5]]), at: .proof)
        await #expect(throws: StrapError.authenticationFailed(AuthStatus(rawValue: 5))) {
            try await makeSession().connect()
        }
        #expect(await !strap.isConnected)
    }

    @Test func repliesToOtherCommandsAreSkipped() async throws {
        let session = try await connected()
        await strap.inject(.reply([[2, 1], [5, 1, 10, 0], [4, 1, 33, 1]]), at: .battery)
        #expect(try await session.readBattery() == BatteryInfo(level: 33, isCharging: true))
    }

    @Test func garbageBetweenMessagesIsIgnored() async throws {
        let session = try await connected()
        for garbage: [UInt8] in [
            [], [0xFF], [3, 1, 0], [3, 3, 0, 9, 0, 1], [3, 15, 0, 1, 0, 1, 0, 0, 0, 0x29, 0, 1],
        ] {
            try await strap.notify(.channelData, garbage)
            try await strap.notify(.channelControl, garbage)
        }
        #expect(try await session.readBattery().level == 77)
        #expect(await session.isReady)
    }

    // MARK: Ordering, extension points, secrets

    @Test func parallelRequestsDoNotMixTheirChunks() async throws {
        let session = try await connected()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask { try await session.setTime() }
                group.addTask {
                    let level = try await session.readBattery().level
                    #expect(level == 77)
                }
            }
            try await group.waitForAll()
        }
        #expect(await strap.received(on: Endpoint.time).count == 10)
        #expect(await strap.received(on: Endpoint.battery).count == 10)
    }

    @Test func handlersCanAnswerWithRawNotifications() async throws {
        await strap.respond(on: Endpoint.history) { payload in
            payload == [2]
                ? [
                    .notification(.historyData, [0, 1, 2]),
                    .message(endpoint: Endpoint.history, payload: [0x10, 2, 1]),
                ]
                : []
        }
        let session = try await connected()
        let packets = await session.values(from: .historyData)
        try await session.setNotifications(true, for: .historyData)
        #expect(try await session.request(Endpoint.history, [2]) { $0.first == 0x10 } == [0x10, 2, 1])
        await session.disconnect()
        var seen: [[UInt8]] = []
        for try await packet in packets { seen.append(packet) }
        #expect(seen == [[0, 1, 2]])
    }

    @Test func theLogHasNoKeyMaterialOrPayloads() async throws {
        let session = try await connected()
        _ = try await session.readBattery()
        try await session.setTime()
        let text = logs.withLock { $0.joined(separator: "\n") }
        #expect(text.contains("authenticated"))
        #expect(!text.contains(key.bytes.hex))
        #expect(text.range(of: "[0-9a-fA-F]{8}", options: .regularExpression) == nil)
    }
}
