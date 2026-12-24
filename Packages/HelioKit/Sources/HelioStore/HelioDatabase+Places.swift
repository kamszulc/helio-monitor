import Foundation
import GRDB
import HelioProtocol

/// A point on the map, in degrees.
public struct Coordinate: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Metres along the surface.
    public func distance(to other: Coordinate) -> Double {
        let radians = Double.pi / 180
        let (from, to) = (latitude * radians, other.latitude * radians)
        let north = sin((to - from) / 2)
        let east = sin((other.longitude - longitude) * radians / 2)
        let part = north * north + cos(from) * cos(to) * east * east
        return 2 * 6_371_000 * asin(min(1, part.squareRoot()))
    }
}

/// Somewhere the user trains, and what they train there.
public struct WorkoutPlace: Identifiable, Equatable, Sendable {
    public static let defaultRadius = 150.0

    public enum Lookup: Equatable, Sendable {
        case done
        /// Has an address and waits for its point. Until then no training can match it.
        case waitingForPoint
        /// Has a point and waits for its address, which only names it.
        case waitingForAddress
        /// There is nothing at the address, so it needs another one.
        case addressNotFound
    }

    public let id: UUID
    /// Empty when the user gave none.
    public var name: String
    public var kind: WorkoutKind
    /// Metres.
    public var radius: Double
    /// As typed, and once it is found as Apple writes it.
    public var address: String?
    public var coordinate: Coordinate?
    /// Nothing was found for the address, or for the point.
    public var isNotFound: Bool

    public init(
        id: UUID = UUID(), name: String = "", kind: WorkoutKind, radius: Double = defaultRadius,
        address: String? = nil, coordinate: Coordinate? = nil, isNotFound: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.radius = radius
        self.address = address
        self.coordinate = coordinate
        self.isNotFound = isNotFound
    }

    public var lookup: Lookup {
        if coordinate == nil { return isNotFound ? .addressNotFound : .waitingForPoint }
        return address == nil && !isNotFound ? .waitingForAddress : .done
    }
}

/// The phone was somewhere for a while, or at one moment.
public struct Stay: Equatable, Sendable {
    public let coordinate: Coordinate
    /// Metres around `coordinate`.
    public let accuracy: Double
    /// UTC epoch seconds.
    public let arrival: Int
    /// The same as `arrival` for one reading. Nil: still there, or nobody noticed the end.
    public let departure: Int?

    public init(coordinate: Coordinate, accuracy: Double, arrival: Int, departure: Int?) {
        self.coordinate = coordinate
        self.accuracy = accuracy
        self.arrival = arrival
        self.departure = departure
    }
}

public struct StoredStay: Equatable, Sendable {
    public let id: Int64
    public let stay: Stay
    /// Belongs to a training, so it is not deleted with the others.
    public let isKept: Bool
}

extension HelioDatabase {
    // MARK: - Places

    /// By name.
    public func places() async throws -> [WorkoutPlace] {
        try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM place ORDER BY name COLLATE NOCASE, id").compactMap(Self.place)
        }
    }

    /// Adds a place or changes the one with the same id.
    public func save(_ place: WorkoutPlace) async throws {
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO place
                        (id, name, kind, radius, address, latitude, longitude, is_not_found)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    place.id.uuidString, place.name, place.kind.rawValue, place.radius, place.address,
                    place.coordinate?.latitude, place.coordinate?.longitude, place.isNotFound,
                ])
        }
    }

    public func deletePlace(_ id: UUID) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM place WHERE id = ?", arguments: [id.uuidString])
        }
    }

    /// Stores what was found for a place. False when the user changed or deleted the place meanwhile, so the answer
    /// is for another question.
    public func saveLookup(
        address: String?, coordinate: Coordinate?, isNotFound: Bool, of asked: WorkoutPlace
    ) async throws -> Bool {
        try await writer.write { db in
            try db.execute(
                sql: """
                    UPDATE place SET address = ?, latitude = ?, longitude = ?, is_not_found = ?
                    WHERE id = ? AND address IS ? AND latitude IS ? AND longitude IS ?
                    """,
                arguments: [
                    address, coordinate?.latitude, coordinate?.longitude, isNotFound, asked.id.uuidString,
                    asked.address, asked.coordinate?.latitude, asked.coordinate?.longitude,
                ])
            return db.changesCount > 0
        }
    }

    /// Nil for a kind of a newer version.
    private static func place(_ row: Row) -> WorkoutPlace? {
        guard let id = UUID(uuidString: row["id"]), let kind = WorkoutKind(rawValue: row["kind"]) else { return nil }
        return WorkoutPlace(
            id: id, name: row["name"], kind: kind, radius: row["radius"], address: row["address"],
            coordinate: (row["latitude"] as Double?) == nil ? nil : coordinate(row),
            isNotFound: row["is_not_found"])
    }

    // MARK: - Stays

    /// iOS tells about a visit twice, on arrival and after the departure; the second one replaces the first.
    public func save(_ stay: Stay) async throws {
        try await writer.write { db in
            if stay.departure != stay.arrival {
                // The arrival may be corrected a little.
                let open = try Row.fetchAll(
                    db, sql: "SELECT * FROM stay WHERE departure IS NULL AND abs(arrival - ?) <= 1800",
                    arguments: [stay.arrival])
                for row in open where Self.coordinate(row).distance(to: stay.coordinate) <= 300 {
                    try db.execute(sql: "DELETE FROM stay WHERE id = ?", arguments: [row["id"] as Int64])
                }
            }
            try db.execute(
                sql: "INSERT INTO stay (latitude, longitude, accuracy, arrival, departure) VALUES (?, ?, ?, ?, ?)",
                arguments: [
                    stay.coordinate.latitude, stay.coordinate.longitude, stay.accuracy, stay.arrival, stay.departure,
                ])
        }
    }

    /// In order of arrival.
    public func stays() async throws -> [StoredStay] {
        try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM stay ORDER BY arrival, id").map { row in
                StoredStay(
                    id: row["id"],
                    stay: Stay(
                        coordinate: Self.coordinate(row), accuracy: row["accuracy"], arrival: row["arrival"],
                        departure: row["departure"]),
                    isKept: row["is_kept"])
            }
        }
    }

    private static func coordinate(_ row: Row) -> Coordinate {
        Coordinate(latitude: row["latitude"], longitude: row["longitude"])
    }

    public func updateStays(keep: [Int64], delete: [Int64]) async throws {
        guard !keep.isEmpty || !delete.isEmpty else { return }
        try await writer.write { db in
            for id in keep { try db.execute(sql: "UPDATE stay SET is_kept = 1 WHERE id = ?", arguments: [id]) }
            for id in delete { try db.execute(sql: "DELETE FROM stay WHERE id = ?", arguments: [id]) }
        }
    }

    /// Nobody needs to know anymore where a deleted workout was. Newer stays go by themselves.
    static func deleteStays(during workout: Range<Int>, in db: Database) throws {
        try db.execute(
            sql: "DELETE FROM stay WHERE is_kept = 1 AND arrival < ? AND ifnull(departure, arrival) >= ?",
            arguments: [workout.upperBound, workout.lowerBound])
    }
}
