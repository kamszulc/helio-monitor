import Foundation

/// One verified, decompressed portion of history, not parsed yet.
public struct HistoryChunk: Equatable, Sendable {
    public let type: HistoryType
    /// Time of the first record. In per-minute types record `i` is `i` minutes later.
    public let firstRecordTime: HistoryTime
    public let payload: [UInt8]
    /// Bytes per record, where the strap says how many records there are: only for activity.
    public let recordSize: Int?

    public init(type: HistoryType, firstRecordTime: HistoryTime, payload: [UInt8], recordSize: Int? = nil) {
        self.type = type
        self.firstRecordTime = firstRecordTime
        self.payload = payload
        self.recordSize = recordSize
    }
}

public struct HistoryResult: Equatable, Sendable {
    public enum End: Equatable, Sendable {
        /// The strap has nothing newer.
        case upToDate
        /// The caller gave no later cursor.
        case cursorNotMoved
        /// The strap offered the same time again, although the cursor moved. Asking further would never end.
        case repeatedTime
    }

    /// Where the next fetch of this type should start.
    public let cursor: Int
    public let chunkCount: Int
    public let end: End
}

/// Fetches history over an authenticated session. Ported from unstrap's `GdspClient.kt` (MIT).
///
/// It stores nothing: a cursor (UTC epoch seconds) goes in and the next one comes out. Fetching never deletes
/// anything from the strap, so the same cursor gives the same data again.
public actor HistoryClient {
    public struct Timeouts: Sendable {
        /// Reply to a request for data or for the version.
        public var reply: Duration = .seconds(20)
        /// Silence during a transfer.
        public var silence: Duration = .seconds(20)
        public var acknowledgement: Duration = .seconds(5)
        /// Packets may still come this long after the end of a transfer was announced.
        public var latePackets: Duration = .milliseconds(300)
        /// Pause before asking a busy strap again.
        public var busy: Duration = .seconds(2)

        public init() {}
    }

    static let maximumAttempts = 3
    /// For one chunk, before and after decompression.
    static let maximumSize = 16 * 1024 * 1024

    private let session: StrapSession
    private let timeouts: Timeouts
    private let clock: any Clock<Duration>
    /// Gets types, attempts and errors; never payloads or times of records.
    private let log: @Sendable (String) -> Void
    private var isSubscribed = false
    private var isFetching = false

    public init(
        session: StrapSession, timeouts: Timeouts = Timeouts(), clock: any Clock<Duration> = ContinuousClock(),
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.session = session
        self.timeouts = timeouts
        self.clock = clock
        self.log = log
    }

    /// The protocol version and the types this strap offers.
    public func queryVersion() async throws -> HistoryVersion {
        switch try await reply(to: HistoryCommand.versionQuery, within: timeouts.reply) {
        case .version(let version): return version
        case .failed(_, let status): throw HistoryError.refused(status)
        default: throw HistoryError.malformedReply
        }
    }

    /// Fetches everything of `type` recorded at `cursor` or later, chunk by chunk.
    ///
    /// `onChunk` parses and stores a chunk and returns the cursor for the next one: just after the last record.
    /// Nil or a cursor that is not later ends the fetch. An error, also one thrown by `onChunk`, ends it too;
    /// the last cursor `onChunk` returned is then the place to resume from.
    public func fetch(
        _ type: HistoryType, since cursor: Int, timeZone: TimeZone = .current,
        onChunk: @Sendable (HistoryChunk) async throws -> Int?
    ) async throws -> HistoryResult {
        var cursor = cursor
        var count = 0
        var previousTime: Int?
        func result(_ end: HistoryResult.End) -> HistoryResult {
            HistoryResult(cursor: cursor, chunkCount: count, end: end)
        }
        while true {
            let chunk: HistoryChunk?
            do {
                chunk = try await fetchChunk(type, since: cursor, timeZone: timeZone, laterThan: previousTime)
            } catch HistoryError.repeatedTime {
                log("history \(type.rawValue): the strap repeats itself, stopping")
                return result(.repeatedTime)
            }
            guard let chunk else { return result(.upToDate) }
            count += 1
            guard let next = try await onChunk(chunk), next > cursor else { return result(.cursorNotMoved) }
            cursor = next
            previousTime = chunk.firstRecordTime.epochSeconds
        }
    }

    /// Fetches one chunk, nil when there is nothing at `cursor` or later. Tries up to three times.
    ///
    /// For types that are fetched once, and for workout details, which use the cursor of their summary.
    /// `laterThan` is the first record time of the chunk before, once the cursor has moved.
    public func fetchChunk(
        _ type: HistoryType, since cursor: Int, timeZone: TimeZone = .current, laterThan previousTime: Int? = nil
    ) async throws -> HistoryChunk? {
        guard !isFetching else { throw HistoryError.alreadyFetching }
        isFetching = true
        defer { isFetching = false }

        if !isSubscribed {
            try await session.setNotifications(true, for: .historyData)
            isSubscribed = true
        }
        let start = HistoryCommand.start(type, since: HistoryTime(epochSeconds: cursor, timeZone: timeZone))
        var attempt = 1
        while true {
            do {
                return try await exchange(type, start: start, laterThan: previousTime)
            } catch let error as HistoryError {
                log("history \(type.rawValue): attempt \(attempt) failed: \(error)")
                guard error.isWorthRetrying, attempt < Self.maximumAttempts else { throw error }
                if error == .refused(.busy) { try await clock.sleep(for: timeouts.busy) }
                attempt += 1
            }
        }
    }

    // MARK: - One exchange

    /// START, TRANSFER, ACK. Without the ACK the strap refuses every later START, so it follows each START,
    /// also after an empty reply and after an error.
    private func exchange(
        _ type: HistoryType, start: [UInt8], laterThan previousTime: Int?
    ) async throws -> HistoryChunk? {
        try Task.checkCancellation()
        do {
            let chunk = try await receive(type, start: start, laterThan: previousTime)
            await acknowledge()
            try Task.checkCancellation()
            return chunk
        } catch let error as HistoryError {
            await acknowledge()
            throw error
        } catch is CancellationError {
            // In a task of its own, because this one can no longer send.
            await Task { [session] in
                try? await session.send(Endpoint.history, HistoryCommand.acknowledge)
            }.value
            throw CancellationError()
        }
    }

    private func receive(
        _ type: HistoryType, start: [UInt8], laterThan previousTime: Int?
    ) async throws -> HistoryChunk? {
        let header: HistoryHeader
        switch try await reply(to: start, within: timeouts.reply) {
        case .nothingNew: return nil
        case .started(let started): header = started
        case .failed(_, let status): throw HistoryError.refused(status)
        default: throw HistoryError.malformedReply
        }
        if let previousTime, header.firstRecordTime.epochSeconds <= previousTime { throw HistoryError.repeatedTime }
        guard header.size <= Self.maximumSize else { throw HistoryError.tooLarge }

        var payload = try await transfer()
        if header.isCompressed { payload = try Inflate.decompress(payload, maximumSize: Self.maximumSize) }
        // More than announced is fine, as in Zepp: the checksum already proved that nothing is missing.
        guard payload.count >= header.size, !type.sizeCountsRecords || payload.count.isMultiple(of: header.size)
        else { throw HistoryError.sizeMismatch(expected: header.size, received: payload.count) }
        return HistoryChunk(
            type: type, firstRecordTime: header.firstRecordTime, payload: payload,
            recordSize: type.sizeCountsRecords ? payload.count / header.size : nil)
    }

    /// Returns the bytes as sent, once their checksum is right.
    private func transfer() async throws -> [UInt8] {
        // A new stream, so packets left over from a failed attempt are not in it.
        let events = await session.events(on: Endpoint.history, from: .historyData)
        try await session.send(Endpoint.history, HistoryCommand.transfer)
        var assembler = HistoryAssembler(maximumSize: Self.maximumSize)
        while true {
            guard let event = try await next(of: events, within: timeouts.silence) else {
                throw HistoryError.dataStopped
            }
            switch event {
            case .value(let packet): try assembler.append(packet)
            case .message(let payload):
                switch HistoryMessage(payload) {
                case .transferred(let checksum?):
                    try await collectLatePackets(of: events, into: &assembler, checksum: checksum)
                    return assembler.bytes
                case .transferred(nil): throw HistoryError.checksumMismatch
                case .failed(HistoryCommand.transfer.first, let status): throw HistoryError.transferFailed(status)
                default: break
                }
            }
        }
    }

    /// The end is announced on another characteristic than the data, so it can overtake the last packets.
    private func collectLatePackets(
        of events: AsyncThrowingStream<StrapEvent, any Error>, into assembler: inout HistoryAssembler,
        checksum: UInt32
    ) async throws {
        while CRC32.checksum(assembler.bytes) != checksum {
            guard let event = try await next(of: events, within: timeouts.latePackets) else {
                throw HistoryError.checksumMismatch
            }
            if case .value(let packet) = event { try assembler.append(packet) }
        }
    }

    /// A missing or negative answer changes nothing for the data already received, so it is only logged.
    private func acknowledge() async {
        do {
            let reply = try await reply(to: HistoryCommand.acknowledge, within: timeouts.acknowledgement)
            if reply != .acknowledged { log("history: the strap did not accept the ACK") }
        } catch {
            log("history: no answer to the ACK: \(error)")
        }
    }

    // MARK: - Waiting

    private func reply(to command: [UInt8], within limit: Duration) async throws -> HistoryMessage? {
        do {
            return HistoryMessage(
                try await session.request(Endpoint.history, command, timeout: limit) {
                    HistoryCommand.isReply($0, to: command)
                })
        } catch StrapError.timeout {
            throw HistoryError.noReply
        }
    }

    /// Nil when nothing came in time; the stream is finished then.
    private func next(
        of events: AsyncThrowingStream<StrapEvent, any Error>, within limit: Duration
    ) async throws -> StrapEvent? {
        do {
            return try await withTimeout(
                limit, clock: clock, error: .timeout(.request(endpoint: Endpoint.history))
            ) {
                for try await event in events { return event }
                // Ends without an event when this task is cancelled or the session is closed.
                try Task.checkCancellation()
                throw StrapError.notConnected
            }
        } catch StrapError.timeout {
            return nil
        }
    }
}
