import Foundation
import GRDB
import HelioProtocol

/// What the user told about themselves. Nil: not given.
public struct UserProfile: Equatable, Sendable {
    public enum Sex: String, Sendable {
        case female, male
    }

    /// A year rather than an age, so it stays right.
    public var birthYear: Int?
    public var sex: Sex?
    public var heightCentimetres: Double?
    public var weightKilograms: Double?
    /// Measured by the user; nil to estimate it from age.
    public var maximumHeartRate: Int?
    /// Sleep the user wants per night; nil to choose it from age.
    public var sleepNeedMinutes: Int?

    public init(
        birthYear: Int? = nil, sex: Sex? = nil, heightCentimetres: Double? = nil, weightKilograms: Double? = nil,
        maximumHeartRate: Int? = nil, sleepNeedMinutes: Int? = nil
    ) {
        self.birthYear = birthYear
        self.sex = sex
        self.heightCentimetres = heightCentimetres
        self.weightKilograms = weightKilograms
        self.maximumHeartRate = maximumHeartRate
        self.sleepNeedMinutes = sleepNeedMinutes
    }
}

extension HelioDatabase {
    // MARK: - Profile

    /// Nil until the user has filled it in.
    public func profile() async throws -> UserProfile? {
        try await writer.read { db in try Self.profile(in: db) }
    }

    /// Removes all daily results when something changed, because they depend on it.
    public func save(_ profile: UserProfile) async throws {
        try await writer.write { db in
            guard try Self.profile(in: db) != profile else { return }
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO profile (id, birth_year, sex, height_cm, weight_kg, max_heart_rate,
                        sleep_need_minutes)
                    VALUES (1, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    profile.birthYear, profile.sex?.rawValue, profile.heightCentimetres, profile.weightKilograms,
                    profile.maximumHeartRate, profile.sleepNeedMinutes,
                ])
            try db.execute(sql: "DELETE FROM daily_result")
        }
    }

    static func profile(in db: Database) throws -> UserProfile? {
        try Row.fetchOne(db, sql: "SELECT * FROM profile").map { row in
            UserProfile(
                birthYear: row["birth_year"], sex: (row["sex"] as String?).flatMap(UserProfile.Sex.init),
                heightCentimetres: row["height_cm"], weightKilograms: row["weight_kg"],
                maximumHeartRate: row["max_heart_rate"], sleepNeedMinutes: row["sleep_need_minutes"])
        }
    }

    // MARK: - Results worked out from the records

    /// Keeps a result for a day, for example the recovery score, so it is not worked out on every launch.
    ///
    /// New records remove the results of their day and all later ones, because baselines look back. So do not
    /// save a result worked out from records that were read before a sync that has finished since;
    /// `updateResults(_:)` makes that impossible.
    ///
    /// - Parameter version: Of the algorithm. Results of another version are never returned.
    public func saveResult(
        _ value: some Encodable & Sendable, kind: String, on day: CalendarDay, version: Int
    ) async throws {
        try await writer.write { db in
            try Self.saveResult(value, kind: kind, on: day, version: version, in: db)
        }
    }

    /// A day that is missing has to be worked out again.
    public func results<Value: Decodable & Sendable>(
        _ type: Value.Type = Value.self, kind: String, in days: ClosedRange<CalendarDay>, version: Int
    ) async throws -> [CalendarDay: Value] {
        try await writer.read { db in try Self.results(type, kind: kind, in: days, version: version, db) }
    }

    static func saveResult(
        _ value: some Encodable, kind: String, on day: CalendarDay, version: Int, in db: Database
    ) throws {
        let encoder = JSONEncoder()
        // Easier to compare. A `Set` still comes in any order.
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(value), as: UTF8.self)
        try db.execute(
            sql: "INSERT OR REPLACE INTO daily_result (kind, day, algorithm_version, value) VALUES (?, ?, ?, ?)",
            arguments: [kind, day.description, version, json])
    }

    static func results<Value: Decodable>(
        _ type: Value.Type, kind: String, in days: ClosedRange<CalendarDay>, version: Int, _ db: Database
    ) throws -> [CalendarDay: Value] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT day, value FROM daily_result
                WHERE kind = ? AND algorithm_version = ? AND day BETWEEN ? AND ?
                """,
            arguments: [kind, version, days.lowerBound.description, days.upperBound.description])
        var results: [CalendarDay: Value] = [:]
        for row in rows {
            guard let day = CalendarDay(row[0] as String) else { continue }
            results[day] = try JSON.decode(row[1]) as Value
        }
        return results
    }

    static func removeResults(from day: CalendarDay?, in db: Database) throws {
        guard let day else { return }
        try db.execute(sql: "DELETE FROM daily_result WHERE day >= ?", arguments: [day.description])
    }
}
