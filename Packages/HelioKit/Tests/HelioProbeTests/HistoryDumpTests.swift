import Foundation
import HelioBLE
import HelioProtocol
import HelioTestSupport
import Testing
import os

@testable import helio_probe

/// The probe's work with history against a simulated strap, with made-up data.
@Suite(.timeLimit(.minutes(1))) struct HistoryDumpTests {
    private static let start = 1_790_000_040
    private let now = Date(timeIntervalSince1970: TimeInterval(start + 86_400))
    private let key: AuthKey
    private let history = SimulatedHistory()
    private let strap: SimulatedStrap
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let lines = OSAllocatedUnfairLock(initialState: [String]())

    init() async throws {
        key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        strap = SimulatedStrap(authKey: key)
        await history.install(on: strap)
        await history.set(.hrvRMSSD, records: Self.hrv(25))
        await history.set(
            .stressAllDay,
            records: [0, 40, 0xFF, 50, 0, 101].enumerated().map { index, value in
                .init(time: Self.start + index * 60, bytes: [value])
            })
        await history.set(
            .activity,
            // Still, then not worn.
            records: (0..<6).map { index in
                .init(time: Self.start + index * 60, bytes: [index < 3 ? 0 : 3, 0, 0, 60, 0, 0, 0, 0])
            })
    }

    private static func hrv(_ count: Int) -> [SimulatedHistory.Record] {
        (0..<count).map { index in
            let time = start + index * 300
            let bytes = (0..<4).map { UInt8(truncatingIfNeeded: time >> ($0 * 8)) }
            return .init(time: time, bytes: bytes + [4, 50])
        }
    }

    private func withSession(_ work: (StrapSession) async throws -> Void) async throws {
        let session = StrapSession(transport: strap, authKey: key)
        try await session.connect()
        try await work(session)
        await session.disconnect()
    }

    private func dump(_ types: [HistoryType], to name: String) throws -> HistoryDump {
        HistoryDump(
            types: types, since: Self.start - 60, folder: try DumpFolder(new: path(name)), now: { [now] in now },
            output: { [lines] line in lines.withLock { $0.append(line) } })
    }

    private func path(_ name: String) -> String { folder.appending(path: name).path(percentEncoded: false) }

    @Test func savesWhatTheStrapSentAndReadsItBack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let dump = try dump([.hrvRMSSD, .stressAllDay, .activity], to: "a")
        try await withSession { try await dump.run(with: HistoryClient(session: $0)) }
        #expect(await dump.outcomes[.hrvRMSSD] == "upToDate")
        #expect(await dump.failures == 0)

        let saved = try DumpFolder(existing: path("a"))
        #expect(try saved.types() == [.activity, .stressAllDay, .hrvRMSSD])
        let entries = try saved.entries(of: .hrvRMSSD)
        #expect(entries.count == 3)
        #expect(entries.flatMap(\.chunk.payload) == Self.hrv(25).flatMap(\.bytes))
        let report = TypeReport(type: .hrvRMSSD, entries: entries)
        #expect(report.records == 25)
        #expect(report.oldest == Self.start)
        #expect(report.newest == Self.start + 24 * 300)
        #expect(report.problems.isEmpty)
        #expect(TypeReport(type: .activity, entries: try saved.entries(of: .activity)).recordSizes == [8])

        // Only the owner can read health data.
        let file = folder.appending(path: "a/type-73/0000.bin").path(percentEncoded: false)
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
        #expect(throws: DumpFolder.Problem.alreadyUsed) { try DumpFolder(new: path("a")) }
    }

    @Test func fetchingAgainGivesTheSameData() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["a", "b"] {
            let dump = try dump([.hrvRMSSD], to: name)
            try await withSession { try await dump.run(with: HistoryClient(session: $0)) }
        }
        let chunks = try ["a", "b"].map { try DumpFolder(existing: path($0)).entries(of: .hrvRMSSD).map(\.chunk) }
        #expect(Comparison(old: chunks[0], new: chunks[1]).same == 3)
        #expect(Comparison(old: chunks[0], new: Array(chunks[1].dropLast())).missing == 1)
    }

    @Test func aRefusedTypeDoesNotStopTheOthers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await history.inject(.refuse(HistoryStatus.unauthorized.rawValue))
        let dump = try dump([.sleep, .hrvRMSSD], to: "a")
        try await withSession { try await dump.run(with: HistoryClient(session: $0)) }
        #expect(await dump.outcomes[.sleep]?.hasPrefix("failed") == true)
        #expect(await dump.outcomes[.hrvRMSSD] == "upToDate")
        #expect(await dump.failures == 1)
    }

    @Test func goesOnAfterALostLink() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let dump = try dump([.hrvRMSSD], to: "a")
        // The second chunk stalls and the link breaks.
        await history.inject(nil, .stall(afterPackets: 1))
        await #expect(throws: StrapError.connectionLost) {
            try await withSession { session in
                let running = Task { try await dump.run(with: HistoryClient(session: session)) }
                #expect(await eventually { await history.transferCount == 2 })
                await strap.dropConnection()
                try await running.value
            }
        }
        await history.install(on: strap)
        // The exchange the lost link left open.
        try await withSession { session in try await dump.run(with: HistoryClient(session: session)) }
        let entries = try DumpFolder(existing: path("a")).entries(of: .hrvRMSSD)
        #expect(entries.flatMap(\.chunk.payload) == Self.hrv(25).flatMap(\.bytes))
    }

    @Test func countsStressZeros() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let dump = try dump([.stressAllDay, .activity], to: "a")
        try await withSession { try await dump.run(with: HistoryClient(session: $0)) }
        let saved = try DumpFolder(existing: path("a"))
        let zeros = StressZeros(
            stress: try saved.entries(of: .stressAllDay).map(\.chunk),
            activity: try saved.entries(of: .activity).map(\.chunk), now: now)
        #expect(zeros.minutes == 6)
        #expect(zeros.zeros == 2)
        #expect(zeros.zerosNotWorn == 1)
        #expect(zeros.gaps == 1)
        #expect(zeros.other == 1)
    }

    @Test func matchesWorkoutsWithTheirDetails() {
        func bytes(_ value: Int, _ count: Int) -> [UInt8] {
            (0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func varint(_ value: Int) -> [UInt8] {
            value < 128 ? [UInt8(value)] : [UInt8(value & 0x7F) | 0x80] + varint(value >> 7)
        }
        func message(_ field: Int, _ value: Int) -> [UInt8] {
            let inner = [0x08] + varint(value)
            return varint(field << 3 | 2) + [UInt8(inner.count)] + inner
        }
        func chunk(_ type: HistoryType, _ payload: [UInt8]) -> HistoryChunk {
            HistoryChunk(
                type: type, firstRecordTime: HistoryTime(epochSeconds: Self.start, timeZone: .gmt), payload: payload)
        }
        let summary = chunk(
            .workoutSummary,
            [0x00, 0x80] + message(2, Self.start) + message(3, 52) + message(7, 10) + message(19, 100))
        func detail(from start: Int) -> HistoryChunk {
            var payload: [UInt8] = [1, 12, 0, 0, 0, 0] + bytes(start * 1000, 8)
            for second in 0..<10 { payload += [8, 3] + bytes(second * 1000, 2) + [100] }
            return chunk(.workoutDetail, payload)
        }
        let good = WorkoutCheck(summaries: [summary], details: [detail(from: Self.start)])
        #expect(good.workouts == 1)
        #expect(good.withDetail == 1)
        #expect(good.dense == 1)
        #expect(good.withAverage == 1)
        #expect(WorkoutCheck(summaries: [summary], details: [detail(from: Self.start + 600)]).withDetail == 0)
        // The detail counts milliseconds, the report seconds.
        #expect(ParsedChunk(detail(from: Self.start), now: now).recordTimes.first == Self.start)
    }

    @Test func noticesNightsThatMakeNoSense() {
        func night(_ stages: [SleepStage], deep: Int?) -> SleepRecord {
            SleepRecord(
                time: 0, day: CalendarDay(year: 2026, month: 10, day: 1), belongTime: 0, version: 1,
                mainSleep: SleepRecord.MainSleep(
                    start: 0, end: 7200, onBed: nil, offBed: nil, stages: stages, averageHeartRate: nil, score: 80,
                    remMinutes: nil, lightMinutes: nil, deepMinutes: deep, awakeMinutes: nil), naps: [])
        }
        let deep = SleepStage(kind: .deep, start: 0, end: 3600)
        let check = SleepCheck([
            night([deep], deep: 60), night([deep], deep: 90), night([], deep: nil),
            night([deep, SleepStage(kind: .light, start: 1800, end: 7200)], deep: 60),
        ])
        #expect(check.nights == 4)
        #expect(check.withoutStages == 1)
        #expect(check.badStages == 1)
        #expect(check.otherTotals == 1)
        #expect(check.oddLength == 0)
        #expect(check.withScore == 4)
    }

    @Test func seesWhatChangedBetweenFetches() {
        func chunk(_ bytes: [UInt8]) -> HistoryChunk {
            HistoryChunk(
                type: .stressAllDay, firstRecordTime: HistoryTime(epochSeconds: Self.start, timeZone: .gmt),
                payload: bytes)
        }
        let comparison = Comparison(old: [chunk([10, 0xFF, 20])], new: [chunk([10, 30, 21, 22])])
        #expect(comparison.extended == 1)
        #expect(comparison.filledBytes == 1)
        #expect(comparison.changedBytes == 1)
        #expect(Comparison(old: [chunk([1, 2])], new: [chunk([1])]).missing == 1)
    }

    @Test func describesTheLiveStreamWithoutValues() {
        let start = Date(timeIntervalSince1970: 0)
        let samples = [(2.0, 60), (3.0, nil), (6.5, 240)].map {
            HeartRateSample(date: start.addingTimeInterval($0.0), bpm: $0.1)
        }
        let report = LiveReport(samples, start: start, end: start.addingTimeInterval(8))
        #expect(report.samples == 3)
        #expect(report.readings == 2)
        #expect(report.outOfRange == 1)
        #expect(report.firstAfter == 2)
        #expect(report.longestGap == 3.5)
        #expect(report.silenceAtEnd == 1.5)
        #expect(!report.line.contains("240"))
    }

    /// The commands that talk to the strap, from start to end. What they print has no measurements.
    @Test func infoAndLiveWork() async throws {
        await strap.respond(on: 0x001D) { _ in [] }
        await strap.respond(on: 0x0048) { payload in
            guard payload == [0x03, 0x01] else { return [] }
            return [
                .message(endpoint: 0x0048, payload: [0x04, 0x01]),
                .message(endpoint: 0x0048, payload: [0x05, 60, 0]),
            ]
        }
        try await withSession { session in
            try await Probe.info(session)
            try await Probe.live(session, seconds: 1, showsValues: false, listening: .milliseconds(100))
        }
        let commands = await strap.received(on: 0x001D).map(\.payload)
        #expect(commands == [[0x04, 0x01], [0x04, 0x00]])
    }

    @Test func exitCodesTellWhatToDo() {
        #expect(Probe.exitCode(for: KeyFile.Problem.missing, permission: .notDetermined) == 3)
        #expect(Probe.exitCode(for: StrapError.wrongKey(.keyMismatch), permission: .allowedAlways) == 5)
        #expect(Probe.exitCode(for: StrapError.timeout(.connecting), permission: .notDetermined) == 4)
        #expect(Probe.exitCode(for: BluetoothError.noPermission, permission: .denied) == 4)
        #expect(Probe.exitCode(for: BluetoothError.notFound, permission: .allowedAlways) == 1)
        // Has nothing to do with Bluetooth.
        #expect(Probe.exitCode(for: DumpFolder.Problem.notADump, permission: .notDetermined) == 1)
    }

    @Test func collectsUntilTheTimeIsUp() async throws {
        // On a busy machine the short time can be up before both are read, so a few tries.
        var collected: [Int] = []
        for _ in 0..<20 where collected != [1, 2] {
            let (stream, continuation) = AsyncThrowingStream<Int, any Error>.makeStream()
            continuation.yield(1)
            continuation.yield(2)
            collected = try await collect(stream, for: .milliseconds(100))
        }
        #expect(collected == [1, 2])
        let (other, more) = AsyncThrowingStream<Int, any Error>.makeStream()
        more.yield(1)
        more.yield(2)
        #expect(try await collect(other, for: .seconds(30), atMost: 1) == [1])
        more.finish(throwing: StrapError.connectionLost)
        await #expect(throws: StrapError.connectionLost) { try await collect(other, for: .seconds(30)) }
    }
}
