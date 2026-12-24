import Foundation
import GRDB
import HelioProtocol

/// When the user usually trains, and what. Every day of the week.
public struct HourRule: Identifiable, Equatable, Sendable {
    public static let minutesOfDay = 24 * 60

    public let id: UUID
    /// Minutes of the local day.
    public var start: Int
    /// Not a part of it anymore. Before `start` when it goes past midnight.
    public var end: Int
    public var kind: WorkoutKind
    /// Of the place. Empty when the user gave none.
    public var name: String

    public init(id: UUID = UUID(), start: Int, end: Int, kind: WorkoutKind, name: String = "") {
        self.id = id
        self.start = start
        self.end = end
        self.kind = kind
        self.name = name
    }

    /// With the same start and end there is no time in it.
    public func contains(_ minute: Int) -> Bool {
        start <= end ? (start..<end).contains(minute) : minute >= start || minute < end
    }
}

extension HelioDatabase {
    // MARK: - Hours

    /// By the start.
    public func hourRules() async throws -> [HourRule] {
        try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM hour_rule ORDER BY start_minute, end_minute, id").compactMap {
                row in
                // Nil for a kind of a newer version.
                guard let id = UUID(uuidString: row["id"]), let kind = WorkoutKind(rawValue: row["kind"]) else {
                    return nil
                }
                return HourRule(
                    id: id, start: row["start_minute"], end: row["end_minute"], kind: kind, name: row["name"])
            }
        }
    }

    /// Adds a rule or changes the one with the same id. Call `updateKinds` afterwards.
    public func save(_ rule: HourRule) async throws {
        try await writer.write { db in
            try db.execute(
                sql:
                    "INSERT OR REPLACE INTO hour_rule (id, start_minute, end_minute, kind, name) VALUES (?, ?, ?, ?, ?)",
                arguments: [rule.id.uuidString, rule.start, rule.end, rule.kind.rawValue, rule.name])
        }
    }

    public func deleteHourRule(_ id: UUID) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM hour_rule WHERE id = ?", arguments: [id.uuidString])
        }
    }

    // MARK: - Partner

    /// Who `WorkoutCompany.partner` is. Nil when the user gave no name.
    public func partnerName() async throws -> String? {
        try await writer.read { db in try String.fetchOne(db, sql: "SELECT name FROM partner") }
    }

    /// - Parameter name: Nil or only spaces to forget it. The marks stay.
    public func setPartnerName(_ name: String?) async throws {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try await writer.write { db in
            if name.isEmpty {
                try db.execute(sql: "DELETE FROM partner")
            } else {
                try db.execute(sql: "INSERT OR REPLACE INTO partner (id, name) VALUES (1, ?)", arguments: [name])
            }
        }
    }
}
