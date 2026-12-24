import Foundation
import GRDB
import HelioTestSupport

@testable import HelioProtocol
@testable import HelioStore
@testable import HelioSync

let warsaw = TimeZone(identifier: "Europe/Warsaw")!
let tokyo = TimeZone(identifier: "Asia/Tokyo")!

/// Start of the workout in unstrap's files: 2026-10-16.
let workoutStart = 1_792_141_453
/// A whole minute some hours before it.
let start = workoutStart / 86_400 * 86_400 - 6 * 3600
let today = Date(timeIntervalSince1970: TimeInterval(workoutStart + 20 * 3600))

let testKey = try! AuthKey(bytes: (0..<16).map { 0x30 + $0 })

func workoutFile(_ name: String) throws -> [UInt8] {
    let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    let folder = root.appending(path: "third_party/unstrap/protocol/src/test/resources/workout")
    return [UInt8](try Data(contentsOf: folder.appending(path: name)))
}

/// Records of every type that `StrapSync` reads, `count` of the simple ones.
func syntheticHistory(_ count: Int = 25, from start: Int = start) throws -> [HistoryType: [SimulatedHistory.Record]] {
    typealias Record = SimulatedHistory.Record
    func minutes(_ count: Int, _ bytes: (UInt8) -> [UInt8]) -> [Record] {
        (0..<count).map { Record(time: start + $0 * 60, bytes: bytes(UInt8($0 % 40))) }
    }
    func timed(every step: Int = 600, _ bytes: (UInt8) -> [UInt8]) -> [Record] {
        (0..<count).map { index in
            var writer = ByteWriter()
            writer.u32(UInt32(start + index * step))
            writer.append(bytes(UInt8(index % 40)))
            return Record(time: start + index * step, bytes: writer.bytes)
        }
    }
    func block(_ time: Int, _ values: [UInt8], wideCount: Bool) -> Record {
        var writer = ByteWriter()
        writer.u32(UInt32(time))
        if wideCount { writer.u32(UInt32(values.count)) } else { writer.u16(UInt16(values.count)) }
        writer.append(values)
        return Record(time: time, bytes: writer.bytes)
    }
    let strengthTraining: [UInt8] = [0x00, 0x80, 0x1A, 2, 0x08, 52]
    return [
        .activity: minutes(count * 2) { [0x50, 10, $0, 60 + $0, 1, 2, 3, 4] },
        .activityExtended: minutes(count) { [1, 2, 0, 0, 1, 2, 3, 4, $0, 6, 100, 0] },
        .stressAllDay: minutes(count) { [20 + $0] },
        // No ambient temperature; 34.xx °C.
        .skinTemperature: minutes(count) { [0xFF, 0x7F, 0x48 + $0, 0x0D, 0x5A, 0x5A, 0x5A, 0x5A] },
        .stressSingle: timed { [30 + $0] },
        .hrvRMSSD: timed { [8, 40 + $0] },
        .hrvSDNN: timed { [8, $0, 0x10, 0, 0] },
        .restingHeartRate: timed(every: 3600) { [8, 50 + $0] },
        .restingHeartRateRealtime: timed(every: 3600) { [8, 50 + $0, 52, 1] },
        .dailyMaxHeartRate: timed(every: 3600) { [8, 140 + $0] },
        .sleepBreathRate: timed { [8, 12 + $0 % 5, 3, 1] },
        .spo2Single: timed { [90 + $0 % 10] },
        .spo2Sleep: timed { [90 + $0 % 10, 30] },
        .secondHeartRate: timed(every: 1) { [60 + $0] },
        .secondHeartRateV2: (0..<count).map { index in
            block(start + index * 300, [60, 61, 0xFF, 62 + UInt8(index % 40)], wideCount: false)
        },
        .sleep: (0..<3).map { index in
            let midnight = start / 86_400 * 86_400 - 2 * 3600 - (2 - index) * 86_400
            let fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight)
            return Record(time: fixture.time, bytes: fixture.bytes)
        },
        .pai: (0..<2).map { index in
            var writer = ByteWriter()
            writer.u8(1)
            writer.u32(UInt32(start + index * 3600))
            writer.u32(8)
            for value in 0..<10 { writer.u32(Float(value + index).bitPattern) }
            for _ in 0..<3 { writer.u16(5) }
            for value in [Float(12), 60] { writer.u32(value.bitPattern) }
            writer.u16(50)
            writer.u16(185)
            writer.append([0, 0])
            return Record(time: start + index * 3600, bytes: writer.bytes)
        },
        .workoutSummary: [
            // Has no detail.
            Record(time: workoutStart - 7200, bytes: strengthTraining),
            Record(time: workoutStart, bytes: try workoutFile("summary_5.bin")),
        ],
        .workoutDetail: [Record(time: workoutStart, bytes: try workoutFile("detail_6.bin"))],
        .workoutEffect: [
            Record(time: workoutStart - 5000, bytes: [0x20, 0xB9, 0x01]),
            Record(time: workoutStart + 1131, bytes: try workoutFile("effect_59.bin")),
        ],
        .recoveryHeartRate: [
            block(workoutStart - 7200, [130, 120, 110], wideCount: true),
            block(workoutStart, [125, 0, 105], wideCount: true),
        ],
    ]
}

/// A strap with history, and a database to sync it to.
struct Setup {
    let strap = SimulatedStrap(authKey: testKey)
    let history = SimulatedHistory()
    let database: HelioDatabase
    let sync: StrapSync

    init(_ records: [HistoryType: [SimulatedHistory.Record]], now: Date = today) async throws {
        database = try HelioDatabase()
        sync = StrapSync(database: database, clock: ManualClock(), now: { now })
        await history.configure {
            $0.packetSize = 200
            $0.singleRecordTypes = [.workoutSummary, .workoutDetail, .workoutEffect]
        }
        await strap.configure { $0.reportedPayloadMTU = 200 }
        for (type, records) in records { await history.set(type, records: records) }
        await history.install(on: strap)
    }

    func connect() async throws -> StrapSession {
        let session = StrapSession(transport: strap, authKey: testKey, clock: ManualClock())
        try await session.connect()
        return session
    }

    /// One sync over a connection of its own.
    @discardableResult
    func run(
        timeZone: TimeZone = warsaw, onProgress: @escaping @Sendable (SyncProgress) -> Void = { _ in }
    ) async throws -> SyncReport {
        let session = try await connect()
        do {
            let report = try await sync.run(with: session, timeZone: timeZone, onProgress: onProgress)
            await session.disconnect()
            return report
        } catch {
            await session.disconnect()
            throw error
        }
    }

    /// The requests for data since the first `count`.
    func starts(after count: Int = 0) async -> [SimulatedHistory.Start] { Array(await history.starts.dropFirst(count)) }

    func cursors() async throws -> [HistoryType: Int] {
        try await database.syncStates().compactMapValues(\.cursor)
    }
}

extension HelioDatabase {
    /// Every row of every table, to compare whole states. Lists of words in results come from a `Set`, whose order
    /// means nothing, so they are sorted.
    func contents() async throws -> [String: [String]] {
        try await writer.read { db in
            var contents: [String: [String]] = [:]
            for table in try Schema.dataTables(db) {
                contents[table] = try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map { row in
                    row.description.replacing(/\[(?:\\"[a-zA-Z]+\\",?)+\]/) { match in
                        match.output.dropFirst().dropLast().split(separator: ",").sorted().joined(separator: ",")
                    }
                }.sorted()
            }
            return contents.filter { !$0.value.isEmpty }
        }
    }
}
