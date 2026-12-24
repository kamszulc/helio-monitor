@testable import HelioProtocol

/// The strap's side of the protocol (unstrap docs/protocol/01) behind `StrapTransport`, for tests without radio.
///
/// Extending it:
/// - `respond(on:with:)` adds or replaces an endpoint's behaviour. The handler may be stateful (an actor) and
///   answer with channel messages and raw notifications, for example history packets on `historyData`.
/// - `push` and `notify` send something on the strap's own initiative, for example live heart rate.
/// - `inject` makes one step fail; `dropConnection` breaks the link at any moment.
///
/// It can be connected again after a disconnect; keys, counters and framing then start anew, while handlers,
/// planned faults and `received` stay.
package actor SimulatedStrap: StrapTransport {
    /// Something the strap sends.
    package enum Outgoing: Equatable, Sendable {
        case message(endpoint: UInt16, payload: [UInt8])
        case notification(StrapCharacteristic, [UInt8])
    }

    package typealias Handler = @Sendable (_ payload: [UInt8]) async -> [Outgoing]

    /// A moment at which a fault can happen.
    package enum Step: Hashable, Sendable {
        case connect
        case versionQuery
        /// A complete message from the phone, told apart by its first byte.
        case message(endpoint: UInt16, command: UInt8)

        package static let services = Step.message(endpoint: 0x0000, command: 0x03)
        package static let keyExchange = Step.message(endpoint: 0x0082, command: 0x04)
        package static let proof = Step.message(endpoint: 0x0082, command: 0x05)
        package static let mtuQuery = Step.message(endpoint: 0x0015, command: 0x01)
        package static let battery = Step.message(endpoint: 0x0029, command: 0x03)
        package static let addAlarm = Step.message(endpoint: 0x000F, command: 0x03)
        package static let deleteAlarm = Step.message(endpoint: 0x000F, command: 0x05)
        package static let replaceAlarm = Step.message(endpoint: 0x000F, command: 0x07)
        package static let listAlarms = Step.message(endpoint: 0x000F, command: 0x09)
        package static let setTime = Step.message(endpoint: 0x0047, command: 0x05)
    }

    package enum Fault: Equatable, Sendable {
        /// The link breaks instead of an answer.
        case disconnect
        /// The message is acknowledged but never answered. For `connect`: the attempt never ends.
        case silence
        /// The message is handled, but its ACK does not come.
        case noAck
        /// The message is ignored and acknowledged with this status.
        case ackStatus(UInt8)
        /// These payloads are sent on the same endpoint (for `versionQuery` on `0016`) instead of the real answer.
        case reply([[UInt8]])
    }

    package struct ReceivedMessage: Equatable, Sendable {
        package let endpoint: UInt16
        package let payload: [UInt8]
        package let wasEncrypted: Bool
        package let askedForAck: Bool
    }

    /// As listed by a real strap, firmware 3.20.0.1, for the endpoints the app uses.
    package static let defaultServices: [UInt16: Bool] = [
        0x0000: false, 0x000F: false, 0x0015: false, 0x0016: false, 0x001D: false, 0x0029: false, 0x0047: false,
        0x0048: false, 0x004B: false,
        0x0082: false,
    ]

    // MARK: What the strap is like; change before connecting.

    /// Nil simulates a strap that was unbound.
    package var authKey: AuthKey?
    /// Endpoint to "requires encryption".
    package var services: [UInt16: Bool]
    package var versionReply: [UInt8] = [2, 2, 1]
    package var firmware: [UInt8] = Array("3.25.0.3".utf8)
    /// The link's limit, as CoreBluetooth would report it.
    package var maximumWriteLength = 244
    /// What the strap reports on `0x0015` and uses for its own chunks after that.
    package var reportedPayloadMTU: UInt16 = 20
    package var batteryPayload: [UInt8] = [0x04, 0x01, 77, 0x00]

    /// `02 version limit titles workdays smart`, as captured by unstrap.
    package var alarmVersion: [UInt8] = [0x02, 3, 10, 0, 0, 0]
    /// The 10-byte records by their number. Adding under a number in use replaces the alarm, like the worst strap.
    package var alarms: [UInt8: [UInt8]] = [:]

    // MARK: What happened.

    package private(set) var isConnected = false
    package private(set) var connectionCount = 0
    /// Complete messages, also those with a fault.
    package private(set) var received: [ReceivedMessage] = []
    /// ACKs the phone wrote for the strap's chunks.
    package private(set) var phoneAcks: [[UInt8]] = []
    /// Values written to `2A39`.
    package private(set) var heartRateControlWrites: [[UInt8]] = []
    package private(set) var subscriptions: Set<StrapCharacteristic> = []
    /// Largest single write on `0016`.
    package private(set) var longestControlWrite = 0

    private var handlers: [UInt16: Handler] = [:]
    /// Nil means that time goes well.
    private var faults: [Step: [Fault?]] = [:]

    // MARK: State of one connection.

    private var link: AsyncThrowingStream<StrapNotification, any Error>.Continuation?
    private var writer = ChunkWriter()
    private var reassembler = ChunkReassembler()
    private var keys = B163.KeyPair()
    private var pendingCipher: ChannelCipher?
    private var cipher: ChannelCipher?
    private var payloadMTU = 20

    private static let challenge = (0..<16).map { UInt8($0 * 5 + 1) }

    package init(authKey: AuthKey?, services: [UInt16: Bool] = SimulatedStrap.defaultServices) {
        self.authKey = authKey
        self.services = services
    }

    /// Changes settings in one go: `await strap.configure { $0.firmware = [] }`.
    package func configure(_ change: @Sendable (isolated SimulatedStrap) -> Void) { change(self) }

    package func respond(on endpoint: UInt16, with handler: @escaping Handler) { handlers[endpoint] = handler }

    /// Faults planned for the same step happen one after another, each once.
    /// `skipping` lets the step go well that many times first.
    package func inject(_ fault: Fault, at step: Step, skipping count: Int = 0) {
        faults[step, default: []] += Array(repeating: nil, count: count) + [fault]
    }

    /// False once every injected fault has happened.
    package var hasPlannedFaults: Bool { faults.values.contains { $0.contains { $0 != nil } } }

    package func received(on endpoint: UInt16) -> [ReceivedMessage] { received.filter { $0.endpoint == endpoint } }

    // MARK: - The strap's own initiative

    package func push(endpoint: UInt16, payload: [UInt8]) throws {
        try send(.message(endpoint: endpoint, payload: payload))
    }

    package func notify(_ characteristic: StrapCharacteristic, _ value: [UInt8]) throws {
        try send(.notification(characteristic, value))
    }

    /// An alarm rings; one without days switches itself off and the strap says so.
    package func ring(_ id: UInt8) throws {
        guard var record = alarms[id], record[4..<8].allSatisfy({ $0 == 0 }) else { return }
        record[0] &= ~0x04
        alarms[id] = record
        try push(endpoint: Endpoint.alarms, payload: [0x0F])
    }

    package func dropConnection(error: (any Error)? = nil) {
        isConnected = false
        subscriptions = []
        cipher = nil
        pendingCipher = nil
        link?.finish(throwing: error)
        link = nil
    }

    // MARK: - StrapTransport

    package func connect() async throws -> AsyncThrowingStream<StrapNotification, any Error> {
        connectionCount += 1
        switch nextFault(at: .connect) {
        case nil: break
        case .silence: try await Task.sleep(for: .seconds(86_400))
        default: throw StrapError.connectionLost
        }
        dropConnection()
        writer = ChunkWriter()
        reassembler = ChunkReassembler()
        keys = B163.KeyPair()
        payloadMTU = 20
        subscriptions = [.channelControl, .channelData]
        isConnected = true
        let (stream, continuation) = AsyncThrowingStream<StrapNotification, any Error>.makeStream()
        link = continuation
        return stream
    }

    package func write(_ value: [UInt8], to characteristic: StrapCharacteristic) async throws {
        try Task.checkCancellation()
        guard isConnected else { throw StrapError.connectionLost }
        switch characteristic {
        case .channelControl where value == [0x01]: try answerVersionQuery()
        case .channelControl: try await receiveChunk(value)
        case .channelData: phoneAcks.append(value)
        case .heartRateControl: heartRateControlWrites.append(value)
        default: throw NotSupported()
        }
    }

    package func read(_ characteristic: StrapCharacteristic) async throws -> [UInt8] {
        guard isConnected else { throw StrapError.connectionLost }
        guard characteristic == .firmwareRevision else { throw NotSupported() }
        return firmware
    }

    package func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic) async throws {
        guard isConnected else { throw StrapError.connectionLost }
        if enabled { subscriptions.insert(characteristic) } else { subscriptions.remove(characteristic) }
    }

    package func disconnect() async { dropConnection() }

    /// The characteristic does not support the operation.
    package struct NotSupported: Error {}

    // MARK: - Receiving

    private func answerVersionQuery() throws {
        switch nextFault(at: .versionQuery) {
        case .disconnect: dropConnection()
        case .silence, .noAck, .ackStatus: break
        case .reply(let replies): for reply in replies { try notify(.channelControl, reply) }
        case nil: try notify(.channelControl, versionReply)
        }
    }

    private func receiveChunk(_ packet: [UInt8]) async throws {
        longestControlWrite = max(longestControlWrite, packet.count)
        let output = reassembler.accept(packet, cipher: &cipher) { _ in true }
        guard let message = output.message else {
            if let ack = output.ack { try notify(.channelControl, ack.packet) }
            return
        }
        received.append(
            ReceivedMessage(
                endpoint: message.endpoint, payload: message.payload, wasEncrypted: message.encrypted,
                askedForAck: output.ack != nil))

        let refusal = refusalStatus(for: message)
        let fault = nextFault(at: .message(endpoint: message.endpoint, command: message.payload.first ?? 0))
        if fault == .disconnect { return dropConnection() }
        if var ack = output.ack, fault != .noAck {
            if case .ackStatus(let status) = fault {
                ack = ChannelAck(
                    sessionID: ack.sessionID, status: AckStatus(rawValue: status), chunkIndex: ack.chunkIndex)
            } else if let refusal {
                ack = ChannelAck(sessionID: ack.sessionID, status: refusal, chunkIndex: ack.chunkIndex)
            }
            try notify(.channelControl, ack.packet)
        }
        guard refusal == nil else { return }
        switch fault {
        case .silence, .ackStatus, .disconnect: return
        case .reply(let payloads):
            for payload in payloads { try push(endpoint: message.endpoint, payload: payload) }
        case nil, .noAck:
            for outgoing in await answers(to: message) { try send(outgoing) }
            // Only now, so the answer to the proof itself still goes out in plain text.
            if message.endpoint == Endpoint.authentication, message.payload.first == AuthHandshake.proofCommand {
                cipher = pendingCipher
                pendingCipher = nil
            }
        }
    }

    private func refusalStatus(for message: ChannelMessage) -> AckStatus? {
        let isOpen = message.endpoint == Endpoint.services || message.endpoint == Endpoint.authentication
        guard let requiresEncryption = services[message.endpoint] else { return isOpen ? nil : .unknownEndpoint }
        if isOpen { return nil }
        if cipher == nil { return .notAuthorized }
        return requiresEncryption && !message.encrypted ? .encryptionRequired : nil
    }

    private func nextFault(at step: Step) -> Fault? {
        guard let planned = faults[step], !planned.isEmpty else { return nil }
        return faults[step]?.removeFirst() ?? nil
    }

    // MARK: - Answers

    private func answers(to message: ChannelMessage) async -> [Outgoing] {
        if let handler = handlers[message.endpoint] { return await handler(message.payload) }
        let reply: [UInt8]? =
            switch (message.endpoint, message.payload.first) {
            case (Endpoint.services, 0x03): servicesReply()
            case (Endpoint.authentication, AuthHandshake.keyExchangeCommand): keyExchangeReply(message.payload)
            case (Endpoint.authentication, AuthHandshake.proofCommand): proofReply(message.payload)
            case (Endpoint.connection, 0x01): mtuReply()
            case (Endpoint.battery, 0x03): batteryPayload
            case (Endpoint.time, TimeSync.setCommand): [0x06, message.payload.count == 12 ? 0x01 : 0x00]
            case (Endpoint.alarms, _): alarmReply(message.payload)
            default: nil
            }
        return reply.map { [.message(endpoint: message.endpoint, payload: $0)] } ?? []
    }

    private func alarmReply(_ payload: [UInt8]) -> [UInt8]? {
        guard let command = payload.first else { return nil }
        func status(_ isDone: Bool) -> [UInt8] { [command + 1, isDone ? 1 : 0] }
        switch (command, payload.count) {
        case (0x01, 1): return alarmVersion
        case (0x09, 1): return [0x0A, UInt8(alarms.count)] + alarms.sorted { $0.key < $1.key }.flatMap(\.value)
        case (0x03, 12), (0x07, 12):
            let id = payload[3]
            guard command == 0x03 ? alarms.count < Int(alarmVersion[2]) : alarms[id] != nil else {
                return status(false)
            }
            alarms[id] = Array(payload[2...])
            return status(true)
        case (0x05, 3): return status(alarms.removeValue(forKey: payload[2]) != nil)
        case (0x0B, _):
            alarms = [:]
            return status(true)
        default: return status(false)
        }
    }

    private func servicesReply() -> [UInt8] {
        var writer = ByteWriter()
        writer.u8(0x04)
        writer.u16(UInt16(services.count))
        for (endpoint, requiresEncryption) in services.sorted(by: { $0.key < $1.key }) {
            writer.u16(endpoint)
            writer.u8(requiresEncryption ? 1 : 0)
        }
        return writer.bytes
    }

    private func keyExchangeReply(_ payload: [UInt8]) -> [UInt8] {
        func status(_ value: UInt8) -> [UInt8] { [0x10, AuthHandshake.keyExchangeCommand, value] }
        guard let authKey else { return status(0x07) }
        guard payload.count == 52, payload.starts(with: AuthHandshake.keyExchangePrefix),
            let secret = try? keys.sharedSecret(with: Array(payload[4...])),
            // The strap's sending counter is the phone's receiving one and the other way round.
            let mirrored = try? ChannelCipher(
                sharedSecret: Array(secret[4..<8] + secret[..<4] + secret[8...]), authKey: authKey)
        else { return status(0x06) }
        pendingCipher = mirrored
        return status(0x01) + Self.challenge + keys.publicKey
    }

    private func proofReply(_ payload: [UInt8]) -> [UInt8] {
        func status(_ value: UInt8) -> [UInt8] { [0x10, AuthHandshake.proofCommand, value] }
        guard let authKey, let pending = pendingCipher else { return status(0x02) }
        guard let byKey = try? AES128.encrypt(key: authKey.bytes, data: Self.challenge),
            let bySession = try? AES128.encrypt(key: pending.sessionKey, data: Self.challenge),
            Array(payload.dropFirst()) == byKey + bySession
        else {
            pendingCipher = nil
            return status(0x26)
        }
        return status(0x01)
    }

    private func mtuReply() -> [UInt8] {
        payloadMTU = Int(reportedPayloadMTU)
        var writer = ByteWriter()
        writer.u8(0x02)
        writer.u16(reportedPayloadMTU)
        return writer.bytes
    }

    // MARK: - Sending

    private func send(_ outgoing: Outgoing) throws {
        guard let link else { throw StrapError.connectionLost }
        switch outgoing {
        case .notification(let characteristic, let value):
            guard subscriptions.contains(characteristic) else { return }
            link.yield(StrapNotification(characteristic: characteristic, value: value))
        case .message(let endpoint, let payload):
            let message: OutgoingMessage
            let mtu = min(max(payloadMTU, 20), maximumWriteLength)
            if services[endpoint] == true, var cipher {
                message = try writer.encrypted(endpoint: endpoint, payload: payload, payloadMTU: mtu, cipher: &cipher)
                self.cipher = cipher
            } else {
                message = try writer.plain(endpoint: endpoint, payload: payload, payloadMTU: mtu)
            }
            for chunk in message.chunks {
                link.yield(StrapNotification(characteristic: .channelData, value: chunk))
            }
        }
    }
}
