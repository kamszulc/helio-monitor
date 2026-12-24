import Foundation
import HelioTestSupport
import Testing
import os

@testable import HelioProtocol

/// Port of GdspClientTest.kt and more, against a simulated strap behind a real session.
@Suite(.timeLimit(.minutes(1))) struct HistoryClientTests {
    private static let start = 1_790_000_000

    private let clock = ManualClock()
    private let history = SimulatedHistory()
    private let strap: SimulatedStrap
    private let session: StrapSession
    private let client: HistoryClient
    private let logs = OSAllocatedUnfairLock(initialState: [String]())

    init() async throws {
        let key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        strap = SimulatedStrap(authKey: key)
        session = StrapSession(transport: strap, authKey: key, clock: clock)
        client = HistoryClient(session: session, clock: clock) { [logs] line in logs.withLock { $0.append(line) } }
        await history.install(on: strap)
        try await session.connect()
    }

    /// `count` records a minute apart, each starting with its time.
    private func records(_ count: Int, size: Int = 8, from time: Int = start) -> [SimulatedHistory.Record] {
        (0..<count).map { index in
            var writer = ByteWriter()
            writer.u32(UInt32(time + index * 60))
            writer.append((4..<size).map { UInt8(truncatingIfNeeded: $0 * 31 + index) })
            return .init(time: time + index * 60, bytes: writer.bytes)
        }
    }

    /// Collects chunks and moves the cursor just past the last record, as the parsers do.
    private actor Collector {
        private(set) var chunks: [HistoryChunk] = []
        private(set) var cursor: Int?
        let recordSize: Int
        init(recordSize: Int = 8) { self.recordSize = recordSize }

        var bytes: [UInt8] { chunks.flatMap(\.payload) }

        func add(_ chunk: HistoryChunk) throws -> Int {
            chunks.append(chunk)
            let next = Int(try chunk.payload.u32(at: chunk.payload.count - recordSize)) + 1
            cursor = next
            return next
        }
    }

    private func expire(_ duration: Duration) async {
        #expect(await eventually { clock.isSleeping(for: duration) })
        clock.advance(by: duration)
    }

    /// Lets the wait for late packets end whenever it starts, until the task is cancelled.
    private func skipWaitsForLatePackets() -> Task<Void, Never> {
        Task { [clock] in
            while !Task.isCancelled {
                if clock.isSleeping(for: .milliseconds(300)) { clock.advance(by: .milliseconds(300)) }
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    private func fetchOne(_ type: HistoryType = .hrvRMSSD) async throws -> HistoryChunk? {
        try await client.fetchChunk(type, since: Self.start, timeZone: .gmt)
    }

    // MARK: Whole fetch

    @Test(arguments: [HistoryType.hrvRMSSD, .activity, .secondHeartRateV2])
    func severalChunksJoinWithoutGapsOrDuplicates(type: HistoryType) async throws {
        let records = records(95)
        await history.set(type, records: records)
        let collector = Collector()
        let result = try await client.fetch(type, since: Self.start - 3600, timeZone: .gmt) {
            try await collector.add($0)
        }
        let last = Self.start + 94 * 60
        #expect(result == HistoryResult(cursor: last + 1, chunkCount: 10, end: .upToDate))
        #expect(await collector.bytes == records.flatMap(\.bytes))
        #expect(
            await collector.chunks.map(\.firstRecordTime.epochSeconds)
                == (0..<10).map { Self.start + $0 * 600 })
        #expect(await collector.chunks.allSatisfy { $0.recordSize == (type == .activity ? 8 : nil) })
        // Every START was closed, the empty one too, and only with the ACK that deletes nothing.
        #expect(await history.starts.count == 11)
        #expect(await history.acks == Array(repeating: [3, 1], count: 11))
        #expect(await !history.isOpen)
        // The same cursor gives the same data again.
        let again = Collector()
        _ = try await client.fetch(type, since: Self.start - 3600, timeZone: .gmt) { try await again.add($0) }
        #expect(await again.chunks == collector.chunks)
    }

    @Test func aChunkLongerThanTheIndexRange() async throws {
        await history.configure { $0.recordsPerChunk = 2000 }
        let records = records(2000)
        await history.set(.hrvRMSSD, records: records)
        #expect(try await fetchOne()?.payload == records.flatMap(\.bytes))
    }

    @Test func nothingNewIsStillAcknowledged() async throws {
        let result = try await client.fetch(.sleep, since: Self.start) { _ in
            Issue.record("no chunk expected")
            return nil
        }
        #expect(result == HistoryResult(cursor: Self.start, chunkCount: 0, end: .upToDate))
        #expect(await history.transferCount == 0)
        #expect(await history.acks == [[3, 1]])
        // The next type is not blocked.
        await history.set(.pai, records: records(1))
        #expect(try await fetchOne(.pai) != nil)
    }

    @Test func cursorAndTimeZoneAreSent() async throws {
        let warsaw = try #require(TimeZone(identifier: "Europe/Warsaw"))
        // The second 02:30 on the night of the change to winter time.
        let time = Int(try Date("2026-10-25T01:30:00Z", strategy: .iso8601).timeIntervalSince1970)
        await history.set(.hrvRMSSD, records: records(3, from: time - 3600) + records(1, from: time))
        let chunk = try await client.fetchChunk(.hrvRMSSD, since: time, timeZone: warsaw)
        #expect(await history.startPayloads.map(\.hex) == ["0149ea070a19021e000401"])
        #expect(chunk?.firstRecordTime == HistoryTime(epochSeconds: time, timeZone: warsaw))
        #expect(chunk?.payload.count == 8)
    }

    @Test func workoutDetailCanBeFetchedBetweenChunks() async throws {
        await history.configure { $0.recordsPerChunk = 1 }
        await history.set(.workoutSummary, records: records(2, size: 40))
        await history.set(.workoutDetail, records: records(2, size: 400))
        let details = Collector(recordSize: 400)
        let result = try await client.fetch(.workoutSummary, since: Self.start, timeZone: .gmt) { summary in
            let cursor = summary.firstRecordTime.epochSeconds
            _ = try await details.add(#require(try await client.fetchChunk(.workoutDetail, since: cursor)))
            return cursor + 1
        }
        #expect(result.chunkCount == 2)
        #expect(await details.chunks.count == 2)
    }

    // MARK: Endless loops

    @Test func aRepeatedTimeEndsTheFetch() async throws {
        await history.set(.hrvRMSSD, records: records(50))
        await history.inject(nil, .headerTime(Self.start))
        let collector = Collector()
        let result = try await client.fetch(.hrvRMSSD, since: Self.start, timeZone: .gmt) {
            try await collector.add($0)
        }
        #expect(result == HistoryResult(cursor: Self.start + 541, chunkCount: 1, end: .repeatedTime))
        #expect(await history.starts.count == 2)
        #expect(await history.acks.count == 2)
    }

    @Test(arguments: [nil, start, start - 60])
    func aCursorThatDoesNotMoveEndsTheFetch(next: Int?) async throws {
        await history.set(.hrvRMSSD, records: records(50))
        let result = try await client.fetch(.hrvRMSSD, since: Self.start) { _ in next }
        #expect(result == HistoryResult(cursor: Self.start, chunkCount: 1, end: .cursorNotMoved))
    }

    // MARK: Errors that go away

    @Test(arguments: [
        SimulatedHistory.Fault.dropPacket(0), .dropPacket(2), .wrongChecksum, .noChecksum, .oversized(by: 1),
        .endStatus(8), .refuse(5), .refuse(4), .startReply([0x10, 1, 1]), .startReply([0x10, 1, 1, 9, 0, 0, 0]),
    ])
    func aFailedAttemptIsRepeated(fault: SimulatedHistory.Fault) async throws {
        let skipping = skipWaitsForLatePackets()
        defer { skipping.cancel() }
        let records = records(10)
        await history.set(.hrvRMSSD, records: records)
        await history.inject(fault, fault)
        #expect(try await fetchOne()?.payload == records.flatMap(\.bytes))
        #expect(await history.starts.map(\.since) == Array(repeating: Self.start, count: 3))
        #expect(await history.acks == Array(repeating: [3, 1], count: 3))
    }

    @Test(arguments: [
        (SimulatedHistory.Fault.dropPacket(2), HistoryError.packetGap(expected: 2, received: 3)),
        (.wrongChecksum, .checksumMismatch), (.noChecksum, .checksumMismatch),
        (.oversized(by: 1), .sizeMismatch(expected: 81, received: 80)),
        (.endStatus(8), .transferFailed(.checksumMismatch)), (.refuse(5), .refused(.invalidState)),
    ])
    func threeFailuresAreFinal(fault: SimulatedHistory.Fault, error: HistoryError) async throws {
        let skipping = skipWaitsForLatePackets()
        defer { skipping.cancel() }
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(fault, fault, fault)
        await #expect(throws: error) { try await fetchOne() }
        #expect(await history.starts.count == 3)
        // The session and the client can go on.
        #expect(try await fetchOne() != nil)
    }

    @Test func activitySizeThatDoesNotDivideTheData() async throws {
        await history.set(.activity, records: records(10))
        await history.inject(.oversized(by: 1), .oversized(by: 1), .oversized(by: 1))
        await #expect(throws: HistoryError.sizeMismatch(expected: 11, received: 80)) { try await fetchOne(.activity) }
    }

    @Test func brokenCompressionIsAnError() async throws {
        await history.set(.secondHeartRateV2, records: records(10))
        await history.inject(.truncatedCompression, .truncatedCompression, .truncatedCompression)
        await #expect(throws: HistoryError.decompressionFailed) { try await fetchOne(.secondHeartRateV2) }
    }

    @Test func repeatedAndLatePacketsAreFine() async throws {
        let records = records(10)
        await history.set(.hrvRMSSD, records: records)
        await history.inject(.doublePackets, .lateLastPacket)
        #expect(try await fetchOne()?.payload == records.flatMap(\.bytes))
        #expect(try await fetchOne()?.payload == records.flatMap(\.bytes))
        #expect(await history.starts.count == 2)
    }

    @Test func aBusyStrapIsAskedAgainAfterAPause() async throws {
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(.refuse(7))
        let result = Task { try await fetchOne() }
        await expire(.seconds(2))
        #expect(try await result.value != nil)
        #expect(await history.starts.count == 2)
    }

    @Test func silenceAfterStartIsRepeated() async throws {
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(.silentStart)
        let result = Task { try await fetchOne() }
        // Otherwise the timeout could cancel the START before the strap has seen it.
        #expect(await eventually { await history.starts.count == 1 })
        await expire(.seconds(20))
        #expect(try await result.value != nil)
        #expect(await history.starts.count == 2)
        #expect(await history.acks.count == 2)
    }

    @Test func silenceDuringATransferIsRepeated() async throws {
        let records = records(10)
        await history.set(.hrvRMSSD, records: records)
        // No packets: each one starts the wait anew, so the clock would have to move after the last.
        await history.inject(.stall(afterPackets: 0))
        let result = Task { try await fetchOne() }
        #expect(await eventually { await history.transferCount == 1 })
        await expire(.seconds(20))
        #expect(try await result.value?.payload == records.flatMap(\.bytes))
        #expect(await history.acks.count == 2)
    }

    // MARK: Errors that stay

    @Test(arguments: [
        HistoryStatus.fastRecharge, .unknownCommand, .invalidParameter, .unauthorized, HistoryStatus(rawValue: 0x77),
    ])
    func aRefusalForGoodIsNotRepeated(status: HistoryStatus) async throws {
        await history.inject(.refuse(status.rawValue))
        await #expect(throws: HistoryError.refused(status)) { try await fetchOne() }
        #expect(await history.starts.count == 1)
        #expect(await history.acks == [[3, 1]])
    }

    @Test func anAbsurdSizeIsNotTransferred() async throws {
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(.oversized(by: 1 << 30))
        await #expect(throws: HistoryError.tooLarge) { try await fetchOne() }
        #expect(await history.transferCount == 0)
    }

    // MARK: Interruptions

    @Test func aLostLinkEndsTheFetchAndTheCursorResumesIt() async throws {
        let records = records(30)
        await history.set(.hrvRMSSD, records: records)
        await history.inject(nil, .stall(afterPackets: 2))
        let collector = Collector()
        let result = Task {
            try await client.fetch(.hrvRMSSD, since: Self.start) { try await collector.add($0) }
        }
        #expect(await eventually { await history.transferCount == 2 })
        await strap.dropConnection()
        await #expect(throws: StrapError.self) { try await result.value }
        #expect(await collector.chunks.count == 1)
        #expect(await history.starts.count == 2)

        // A new connection; the strap still has the unfinished exchange open.
        let key = try #require(await strap.authKey)
        let session = StrapSession(transport: strap, authKey: key, clock: clock)
        try await session.connect()
        let cursor = try #require(await collector.cursor)
        let rest = try await HistoryClient(session: session, clock: clock).fetch(.hrvRMSSD, since: cursor) {
            try await collector.add($0)
        }
        #expect(rest.end == .upToDate)
        #expect(await collector.bytes == records.flatMap(\.bytes))
    }

    @Test func cancellingClosesTheExchange() async throws {
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(.stall(afterPackets: 2))
        let result = Task { try await fetchOne() }
        #expect(await eventually { await history.transferCount == 1 })
        result.cancel()
        await #expect(throws: CancellationError.self) { try await result.value }
        #expect(await eventually { await !history.isOpen })
        #expect(await history.acks == [[3, 1]])
        #expect(try await fetchOne() != nil)
        #expect(await history.starts.count == 2)
    }

    @Test func anErrorWhileStoringEndsTheFetch() async throws {
        struct DiskFull: Error {}
        await history.set(.hrvRMSSD, records: records(30))
        await #expect(throws: DiskFull.self) {
            try await client.fetch(.hrvRMSSD, since: Self.start) { _ in throw DiskFull() }
        }
        #expect(await history.starts.count == 1)
        #expect(await !history.isOpen)
    }

    @Test func onlyOneExchangeAtATime() async throws {
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(.stall(afterPackets: 1))
        let first = Task { try await fetchOne() }
        #expect(await eventually { await history.transferCount == 1 })
        await #expect(throws: HistoryError.alreadyFetching) { try await fetchOne(.sleep) }
        first.cancel()
        _ = await first.result
    }

    // MARK: Version, pushes, log

    @Test func versionGivesTheSupportedTypes() async throws {
        await history.set(.activity, records: [])
        await history.set(.sleep, records: [])
        let version = try await client.queryVersion()
        #expect(version.version == 3)
        #expect(version.supportedTypes == [.activity, .sleep])
    }

    @Test func aPushDuringATransferIsIgnored() async throws {
        let records = records(10)
        await history.set(.hrvRMSSD, records: records)
        await history.inject(.stall(afterPackets: 0))
        let result = Task { try await fetchOne() }
        #expect(await eventually { await history.transferCount == 1 })
        try await strap.push(endpoint: Endpoint.history, payload: [0x11, 5])
        let data = records.flatMap(\.bytes)
        try await strap.notify(.historyData, [0] + data)
        var end = ByteWriter()
        end.append([0x10, 2, 1])
        end.u32(CRC32.checksum(data))
        try await strap.push(endpoint: Endpoint.history, payload: end.bytes)
        #expect(try await result.value?.payload == data)
    }

    @Test func theLogHasNoPayloadsOrTimes() async throws {
        let skipping = skipWaitsForLatePackets()
        defer { skipping.cancel() }
        await history.set(.hrvRMSSD, records: records(10))
        await history.inject(.wrongChecksum, .dropPacket(1))
        _ = try await fetchOne()
        let text = logs.withLock { $0.joined(separator: "\n") }
        #expect(text.contains("attempt 2 failed"))
        #expect(text.range(of: "[0-9a-fA-F]{8}", options: .regularExpression) == nil)
    }
}
