import Foundation

/// Something `StrapSession.events(on:from:)` delivers.
enum StrapEvent: Equatable, Sendable {
    /// Payload of a channel message.
    case message([UInt8])
    /// Value of a characteristic outside the channel.
    case value([UInt8])
}

/// One authenticated connection to the strap: version query, service list, authentication, then requests.
/// Ported from unstrap's `ChannelSession.kt` (MIT).
///
/// A session serves one connection, so no counter or key can leak into the next one. After an error, a lost
/// link or `disconnect()` create a new session; the transport can be reused.
public actor StrapSession {
    public struct Timeouts: Sendable {
        /// Finding the strap and connecting.
        /// Nil: as long as the transport tries. For a transport that waits for the strap to come into range.
        public var connect: Duration? = .seconds(45)
        public var version: Duration = .seconds(5)
        public var services: Duration = .seconds(5)
        public var authentication: Duration = .seconds(15)
        public var request: Duration = .seconds(10)
        /// How long an encrypted message waits for the strap's ACK.
        public var acknowledgement: Duration = .seconds(2)

        public init() {}
    }

    private enum State {
        case idle
        case connecting
        case ready
        /// The error for calls made from now on.
        case closed(StrapError)
    }

    private enum Incoming: Sendable {
        case version([UInt8])
        case ack(ChannelAck)
        case message(ChannelMessage)
        /// Anything outside the channel: history data, heart rate measurement.
        case raw(StrapNotification)
    }

    private struct Listener {
        let receive: @Sendable (Incoming) -> Void
        let finish: @Sendable ((any Error)?) -> Void
    }

    private let transport: any StrapTransport
    private let authKey: AuthKey
    private let timeouts: Timeouts
    let clock: any Clock<Duration>
    /// Gets protocol steps and errors; never key material, payloads or health data.
    let log: @Sendable (String) -> Void
    /// The newest task of each live stream (Live/LiveStreams.swift).
    var liveTasks: [LiveKind: Task<Void, Never>] = [:]
    /// Everybody who listens to the one heart rate measurement, and the task that passes it on.
    var heartRateListeners: [UUID: AsyncThrowingStream<HeartRateSample, any Error>.Continuation] = [:]
    var heartRateRelay: (id: UUID, task: Task<Void, Never>)?

    /// The newest reading or change of alarms (Services/Alarms.swift).
    var lastAlarmWork: Task<Void, Never>?

    private var state = State.idle
    private var receiver: Task<Void, Never>?
    private var listeners: [Int: Listener] = [:]
    private var nextListenerID = 0

    private var writer = ChunkWriter()
    private var reassembler = ChunkReassembler()
    /// Set just before the proof is sent, so an encrypted message right behind the strap's answer is readable.
    private var cipher: ChannelCipher?
    private var isAuthenticated = false
    private var lastSend: Task<Void, Never>?
    /// False once the strap failed to acknowledge an encrypted message; then we stop waiting for those ACKs.
    private var awaitsAcks = true

    public private(set) var version: ChannelVersion?
    private(set) var services = ServiceList()
    private(set) var payloadMTU = ConnectionCodec.defaultPayloadMTU

    public init(
        transport: any StrapTransport, authKey: AuthKey, timeouts: Timeouts = Timeouts(),
        clock: any Clock<Duration> = ContinuousClock(), log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.transport = transport
        self.authKey = authKey
        self.timeouts = timeouts
        self.clock = clock
        self.log = log
    }

    deinit { receiver?.cancel() }

    // MARK: - Connection

    public var isReady: Bool {
        if case .ready = state { true } else { false }
    }

    /// Connects and authenticates. On any error, also cancellation, the link is closed again.
    public func connect() async throws {
        guard case .idle = state else { throw StrapError.sessionAlreadyUsed }
        state = .connecting
        do {
            let notifications = try await withTimeout(
                timeouts.connect, clock: clock, error: .timeout(.connecting)
            ) { [transport] in try await transport.connect() }
            try checkOpen()
            receive(notifications)
            try await negotiateVersion()
            try await loadServices()
            try await authenticate()
            try await negotiatePayloadMTU()
            try Task.checkCancellation()
            try checkOpen()
            state = .ready
        } catch {
            close(.notConnected)
            await transport.disconnect()
            throw error
        }
    }

    /// Ends everything in progress with `StrapError.notConnected`.
    public func disconnect() async {
        await stopLive()
        close(.notConnected)
        await transport.disconnect()
    }

    /// Returns when the session is over: normally after `disconnect()`, with an error when the link was lost.
    public func waitUntilClosed() async throws {
        for try await _ in listen({ _ in Never?.none }) {}
        try Task.checkCancellation()
    }

    private func close(_ error: StrapError, reason: (any Error)? = nil) {
        if case .closed = state { return }
        state = .closed(error)
        receiver?.cancel()
        cipher = nil
        isAuthenticated = false
        let finished = listeners.values
        listeners = [:]
        for listener in finished { listener.finish(reason) }
    }

    private func checkOpen() throws(StrapError) {
        switch state {
        case .idle: throw .notConnected
        case .connecting, .ready: return
        case .closed(let error): throw error
        }
    }

    private func negotiateVersion() async throws {
        let replies = listen { incoming -> [UInt8]? in
            if case .version(let reply) = incoming { reply } else { nil }
        }
        let reply = try await withTimeout(timeouts.version, clock: clock, error: .timeout(.versionQuery)) {
            try await self.writeRaw(ChannelVersion.request, to: .channelControl)
            return try await self.first(of: replies)
        }
        let version = try ChannelVersion(reply: reply)
        self.version = version
        log("channel version \(version.version), encryption \(version.encryptionEnabled)")
    }

    private func loadServices() async throws {
        // Like Zepp, without asking for an ACK.
        let reply = try await request(
            Endpoint.services, ServiceList.request, timeout: timeouts.services, wantsAck: false,
            matching: ServiceList.isReply)
        services = try ServiceList(reply: reply)
        let names = services.endpoints.sorted { $0.key < $1.key }.map { $0.key.hexString + ($0.value ? "*" : "") }
        log("services: \(names.joined(separator: " "))")
    }

    private func authenticate() async throws {
        let handshake = AuthHandshake(authKey: authKey)
        let exchange = try await authRequest(handshake.keyExchangeRequest, command: AuthHandshake.keyExchangeCommand)
        let proof = try handshake.proof(for: exchange)
        cipher = proof.cipher
        try AuthHandshake.verify(await authRequest(proof.request, command: AuthHandshake.proofCommand))
        isAuthenticated = true
        log("authenticated")
    }

    private func authRequest(_ payload: [UInt8], command: UInt8) async throws -> [UInt8] {
        try await request(Endpoint.authentication, payload, timeout: timeouts.authentication) {
            AuthHandshake.isReply($0, to: command)
        }
    }

    /// Everything works with the default size, so a missing reply is not an error.
    private func negotiatePayloadMTU() async throws {
        guard supports(Endpoint.connection) else { return }
        do {
            // `handle` stores the value, because the strap also reports changes on its own.
            _ = try await request(
                Endpoint.connection, ConnectionCodec.mtuQuery, matching: ConnectionCodec.isMTUReport)
        } catch StrapError.timeout {
            log("no reply to the MTU query")
        }
        log("payload MTU \(payloadMTU)")
    }

    // MARK: - Services

    public func readBattery() async throws -> BatteryInfo {
        try BatteryInfo(
            payload: await request(Endpoint.battery, BatteryInfo.request, matching: BatteryInfo.isReply))
    }

    /// Nil when the strap reports no readable version.
    public func readFirmwareVersion() async throws -> String? {
        try checkOpen()
        let value = try await transport.read(.firmwareRevision)
        let text = String(bytes: value.prefix { $0 != 0 }, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    public func setTime(_ date: Date = Date(), timeZone: TimeZone = .current) async throws {
        let request = TimeSync.setRequest(date, timeZone: timeZone)
        try TimeSync.verify(await self.request(Endpoint.time, request, matching: TimeSync.isReply))
    }

    // MARK: - Messages

    func supports(_ endpoint: UInt16) -> Bool { services.contains(endpoint) }

    /// Payloads of all messages on `endpoint` from now on. The stream finishes after `disconnect()` and throws
    /// when the link is lost.
    package func messages(on endpoint: UInt16) -> AsyncThrowingStream<[UInt8], any Error> {
        messages(on: endpoint, matching: { _ in true })
    }

    /// Values of a characteristic outside the channel from now on, once `setNotifications` turned them on.
    /// Finishes like `messages(on:)`.
    func values(from characteristic: StrapCharacteristic) -> AsyncThrowingStream<[UInt8], any Error> {
        listen { incoming in
            if case .raw(let value) = incoming, value.characteristic == characteristic { value.value } else { nil }
        }
    }

    /// Messages on `endpoint` and values of `characteristic` in one stream, in the order they arrived.
    /// Finishes like `messages(on:)`.
    func events(
        on endpoint: UInt16, from characteristic: StrapCharacteristic
    ) -> AsyncThrowingStream<StrapEvent, any Error> {
        listen { incoming in
            switch incoming {
            case .message(let message) where message.endpoint == endpoint: .message(message.payload)
            case .raw(let value) where value.characteristic == characteristic: .value(value.value)
            default: nil
            }
        }
    }

    func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic) async throws {
        try checkOpen()
        try await transport.setNotifications(enabled, for: characteristic)
    }

    /// Writes to `2A39`, for straps without live heart rate in the channel.
    func writeHeartRateControl(_ value: [UInt8]) async throws { try await writeRaw(value, to: .heartRateControl) }

    /// Sends a message and returns the first reply on the same endpoint that satisfies `matches`.
    func request(
        _ endpoint: UInt16, _ payload: [UInt8], timeout: Duration? = nil, wantsAck: Bool = true,
        matching matches: @escaping @Sendable ([UInt8]) -> Bool
    ) async throws -> [UInt8] {
        // Listen first, so a fast reply is not missed.
        let replies = messages(on: endpoint, matching: matches)
        return try await withTimeout(
            timeout ?? timeouts.request, clock: clock, error: .timeout(.request(endpoint: endpoint))
        ) {
            try await self.send(endpoint, payload, wantsAck: wantsAck)
            return try await self.first(of: replies)
        }
    }

    /// Sends a message, encrypted when the strap requires it for the endpoint. Messages go out one at a time,
    /// in the order of calls. `wantsAck` false is for messages the strap does not acknowledge.
    func send(_ endpoint: UInt16, _ payload: [UInt8], wantsAck: Bool = true) async throws {
        try AllowedCommands.check(endpoint: endpoint, payload: payload)
        let previous = lastSend
        let current = Task {
            await previous?.value
            try Task.checkCancellation()
            try await self.transmit(endpoint, payload, wantsAck: wantsAck)
        }
        lastSend = Task { _ = await current.result }
        try await withTaskCancellationHandler {
            try await current.value
        } onCancel: {
            current.cancel()
        }
    }

    private func transmit(_ endpoint: UInt16, _ payload: [UInt8], wantsAck: Bool) async throws {
        guard try await transmitOnce(endpoint, payload, wantsAck: wantsAck) == .packetLost else { return }
        log("the strap lost a message on \(endpoint.hexString), sending it again")
        _ = try await transmitOnce(endpoint, payload, wantsAck: wantsAck)
    }

    /// Returns the strap's ACK status for an encrypted message, nil when none was awaited or none came.
    private func transmitOnce(_ endpoint: UInt16, _ payload: [UInt8], wantsAck: Bool) async throws -> AckStatus? {
        let maximumWriteLength = await transport.maximumWriteLength
        // No suspension from here until the message is built: ciphers and counters must not change in between.
        try checkOpen()
        guard isKnown(endpoint) else { throw StrapError.endpointUnavailable(endpoint) }
        let mtu = min(payloadMTU, maximumWriteLength)
        let encrypts = isAuthenticated && version?.encryptionEnabled == true && services.requiresEncryption(endpoint)
        guard encrypts, var cipher else {
            let message = try writer.plain(endpoint: endpoint, payload: payload, payloadMTU: mtu, wantsAck: wantsAck)
            for chunk in message.chunks { try await transport.write(chunk, to: .channelControl) }
            return nil
        }
        let message = try writer.encrypted(endpoint: endpoint, payload: payload, payloadMTU: mtu, cipher: &cipher)
        self.cipher = cipher
        // Zepp also matches ACKs on the session id only.
        let acks = listen { incoming -> AckStatus? in
            if case .ack(let ack) = incoming, ack.sessionID == message.sessionID { ack.status } else { nil }
        }
        for chunk in message.chunks { try await transport.write(chunk, to: .channelControl) }
        guard awaitsAcks else { return nil }
        do {
            let status = try await withTimeout(
                timeouts.acknowledgement, clock: clock, error: .timeout(.acknowledgement)
            ) { try await self.first(of: acks) }
            if status != .success { log("ACK status \(status.rawValue) on \(endpoint.hexString)") }
            return status
        } catch StrapError.timeout(.acknowledgement) {
            awaitsAcks = false
            log("no ACK for an encrypted message on \(endpoint.hexString), not waiting for them any more")
            return nil
        }
    }

    private func writeRaw(_ value: [UInt8], to characteristic: StrapCharacteristic) async throws {
        try AllowedCommands.checkRaw(value, to: characteristic)
        try checkOpen()
        try await transport.write(value, to: characteristic)
    }

    // MARK: - Receiving

    /// Before the service list arrives only these two endpoints are in use.
    private func isKnown(_ endpoint: UInt16) -> Bool {
        endpoint == Endpoint.services || endpoint == Endpoint.authentication || supports(endpoint)
    }

    private func receive(_ notifications: AsyncThrowingStream<StrapNotification, any Error>) {
        receiver = Task { [weak self] in
            do {
                for try await notification in notifications { await self?.handle(notification) }
                await self?.linkEnded(StrapError.connectionLost)
            } catch {
                await self?.linkEnded(error)
            }
        }
    }

    private func linkEnded(_ reason: any Error) {
        if case .closed = state { return }
        log("link ended: \(reason)")
        close(.connectionLost, reason: reason)
    }

    private func handle(_ notification: StrapNotification) async {
        guard (try? checkOpen()) != nil else { return }
        switch notification.characteristic {
        case .channelControl:
            if ChannelVersion.isReply(notification.value) {
                deliver(.version(notification.value))
            } else if let ack = ChannelAck(packet: notification.value) {
                deliver(.ack(ack))
            }
        case .channelData:
            await handleChunk(notification.value)
        default:
            deliver(.raw(notification))
        }
    }

    private func handleChunk(_ packet: [UInt8]) async {
        let output = reassembler.accept(packet, cipher: &cipher, isKnownEndpoint: isKnown)
        if let reason = output.dropped { log("dropped an incoming message: \(reason)") }
        if let message = output.message { handleMessage(message) }
        guard let ack = output.ack else { return }
        do {
            try await writeRaw(ack.packet, to: .channelData)
        } catch {
            log("could not acknowledge a chunk: \(error)")
        }
    }

    private func handleMessage(_ message: ChannelMessage) {
        switch message.endpoint {
        case Endpoint.connection:
            if message.payload.first == ConnectionCodec.ping {
                // Not awaited: sending may wait for an ACK that only this receiving task can deliver.
                Task { try? await self.send(Endpoint.connection, ConnectionCodec.pong, wantsAck: false) }
            } else if let mtu = ConnectionCodec.payloadMTU(message.payload) {
                payloadMTU = mtu
            }
        case Endpoint.services:
            if services.apply(change: message.payload) { log("the strap changed its service list") }
        default:
            break
        }
        deliver(.message(message))
    }

    private func deliver(_ incoming: Incoming) {
        for listener in listeners.values { listener.receive(incoming) }
    }

    private func messages(
        on endpoint: UInt16, matching matches: @escaping @Sendable ([UInt8]) -> Bool
    ) -> AsyncThrowingStream<[UInt8], any Error> {
        listen { incoming in
            guard case .message(let message) = incoming, message.endpoint == endpoint, matches(message.payload)
            else { return nil }
            return message.payload
        }
    }

    /// The listener is removed when nobody holds the stream any more.
    private func listen<Value: Sendable>(
        _ transform: @escaping @Sendable (Incoming) -> Value?
    ) -> AsyncThrowingStream<Value, any Error> {
        let (stream, continuation) = AsyncThrowingStream<Value, any Error>.makeStream()
        do {
            try checkOpen()
        } catch {
            continuation.finish(throwing: error)
            return stream
        }
        let id = nextListenerID
        nextListenerID += 1
        listeners[id] = Listener(
            receive: { if let value = transform($0) { continuation.yield(value) } },
            finish: { continuation.finish(throwing: $0) })
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in await self?.removeListener(id) }
        }
        return stream
    }

    private func removeListener(_ id: Int) { listeners[id] = nil }

    private func first<Value: Sendable>(of stream: AsyncThrowingStream<Value, any Error>) async throws -> Value {
        for try await value in stream { return value }
        // The stream ends without a value when this task is cancelled or the session is closed.
        try Task.checkCancellation()
        throw StrapError.notConnected
    }
}
