import Foundation
import GRDB
import HelioProtocol

/// How far one history type has been read.
public struct SyncState: Equatable, Sendable {
    /// Where to ask from next. Nil: never read, or reset.
    public let cursor: Int?
    /// When this type was last read to its end. Nil: never, or the strap does not offer it anymore.
    public let lastSuccess: Date?
    /// Read as far back as the strap may remember, not only since the first sync.
    public var isPastRead = false
}

extension HelioDatabase {
    /// Stores the records of one chunk together with the cursor after them. Call it from
    /// `HistoryClient.fetch(onChunk:)` before returning `parsed.nextCursor`, also when there are no records.
    ///
    /// Saving the same chunk again changes nothing. A chunk that was not fully understood is kept as it came.
    /// Daily results that new data makes outdated are removed.
    ///
    /// - Parameter timeZone: The one the chunk was requested and parsed with; for records without an offset.
    public func save(
        _ parsed: ParsedHistory, from chunk: HistoryChunk, timeZone: TimeZone = .current
    ) async throws {
        try await writer.write { db in
            let firstChanged = try Self.save(parsed.records, timeZone: timeZone, in: db)
            try Self.removeResults(from: firstChanged, in: db)
            try Self.keep(chunk, isIncomplete: parsed.isIncomplete, in: db)
            try Self.moveCursor(of: chunk.type, to: parsed.nextCursor, in: db)
        }
    }

    /// Only for a chunk with nothing to store, for example one that cannot be read but should not hold back
    /// later ones. The cursor never moves back; see `resetCursor(of:)`.
    public func moveCursor(of type: HistoryType, to cursor: Int) async throws {
        try await writer.write { db in try Self.moveCursor(of: type, to: cursor, in: db) }
    }

    /// Makes the next sync read `type` from the beginning. Stored records stay.
    public func resetCursor(of type: HistoryType) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE sync_state SET cursor = NULL WHERE type = ?", arguments: [type.rawValue])
        }
    }

    /// Call when `type` was read to its end, also when there was nothing new.
    public func markSynced(_ type: HistoryType, at date: Date = .now) async throws {
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO sync_state (type, last_success) VALUES (?, ?)
                    ON CONFLICT (type) DO UPDATE SET last_success = excluded.last_success
                    """,
                arguments: [type.rawValue, Int(date.timeIntervalSince1970)])
        }
    }

    /// Call when nothing older than the stored records of `type` is left on the strap. It stays so also after
    /// `resetCursor(of:)`: the records do.
    public func markPastRead(_ type: HistoryType) async throws {
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO sync_state (type, is_past_read) VALUES (?, 1)
                    ON CONFLICT (type) DO UPDATE SET is_past_read = 1
                    """,
                arguments: [type.rawValue])
        }
    }

    /// Call for types the strap does not offer (anymore), so that nobody waits for their next read. The cursors stay.
    public func markNotOffered(_ types: [HistoryType]) async throws {
        try await writer.write { db in
            for type in types {
                try db.execute(
                    sql: "UPDATE sync_state SET last_success = NULL WHERE type = ?", arguments: [type.rawValue])
            }
        }
    }

    public func syncStates() async throws -> [HistoryType: SyncState] {
        try await writer.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT type, cursor, last_success, is_past_read FROM sync_state")
            return Dictionary(
                uniqueKeysWithValues: rows.map { row in
                    let success: Int? = row[2]
                    let state = SyncState(
                        cursor: row[1], lastSuccess: success.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                        isPastRead: row[3])
                    return (HistoryType(rawValue: row[0]), state)
                })
        }
    }

    /// Chunks that were not fully understood, to parse again after the parser gets better.
    public func unreadChunks() async throws -> [HistoryChunk] {
        try await writer.read { db in
            let sql = """
                SELECT type, first_time, utc_offset, payload, record_size FROM unread_chunk ORDER BY type, first_time
                """
            return try Row.fetchAll(db, sql: sql).map { row in
                HistoryChunk(
                    type: HistoryType(rawValue: row[0]),
                    firstRecordTime: HistoryTime(
                        epochSeconds: row[1], timeZone: TimeZone(secondsFromGMT: row[2]) ?? .gmt),
                    payload: [UInt8](row[3] as Data), recordSize: row[4])
            }
        }
    }

    static func moveCursor(of type: HistoryType, to cursor: Int?, in db: Database) throws {
        guard let cursor else { return }
        try db.execute(
            sql: """
                INSERT INTO sync_state (type, cursor) VALUES (?, ?)
                ON CONFLICT (type) DO UPDATE SET cursor = max(coalesce(cursor, 0), excluded.cursor)
                """,
            arguments: [type.rawValue, cursor])
    }

    private static func keep(_ chunk: HistoryChunk, isIncomplete: Bool, in db: Database) throws {
        let time = chunk.firstRecordTime
        try db.execute(
            sql: "DELETE FROM unread_chunk WHERE type = ? AND first_time = ?",
            arguments: [chunk.type.rawValue, time.epochSeconds])
        guard isIncomplete else { return }
        try db.execute(
            sql: """
                INSERT INTO unread_chunk (type, first_time, utc_offset, payload, record_size) VALUES (?, ?, ?, ?, ?)
                """,
            arguments: [
                chunk.type.rawValue, time.epochSeconds, time.utcOffset, Data(chunk.payload), chunk.recordSize,
            ])
    }

    /// Returns the first day that changed.
    private static func save(_ records: HealthRecords, timeZone: TimeZone, in db: Database) throws -> CalendarDay? {
        func save<Record>(_ records: [Record], _ series: Series<Record>) throws -> CalendarDay? {
            try series.save(records, timeZone: timeZone, in: db)
        }
        return switch records {
        case .activity(let records): try save(records, .activity)
        case .activityExtended(let records): try save(records, .activityExtended)
        case .sleep(let records): try saveSleep(records, timeZone: timeZone, in: db)
        case .heartRate(let records): try save(records, .heartRate)
        case .hrvRMSSD(let records): try save(records, .hrvRMSSD)
        case .hrvSDNN(let records): try save(records, .hrvSDNN)
        case .restingHeartRate(let records): try save(records, .restingHeartRate)
        case .restingHeartRateRealtime(let records): try save(records, .restingHeartRateRealtime)
        case .dailyMaxHeartRate(let records): try save(records, .dailyMaxHeartRate)
        case .spo2(let records): try save(records, .spo2)
        case .sleepSpO2(let records): try save(records, .sleepSpO2)
        case .stress(let records): try save(records, .stress)
        case .skinTemperature(let records): try save(records, .skinTemperature)
        case .breathRate(let records): try save(records, .breathRate)
        case .pai(let records): try save(records, .pai)
        case .unreadable: nil
        }
    }
}
