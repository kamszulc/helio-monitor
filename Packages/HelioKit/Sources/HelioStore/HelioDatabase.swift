import Foundation
import GRDB
import HelioProtocol

/// Everything the app knows, in one SQLite file. The strap's auth key is not here: it lives in the Keychain.
///
/// Every method is one transaction and runs off the caller's thread. A cancelled task rolls its write back.
public final class HelioDatabase: Sendable {
    /// Background sync has to work while the phone is locked, so not `.complete`.
    static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication
    /// False keeps health data out of iCloud and computer backups.
    static let isIncludedInBackup = false

    let writer: any DatabaseWriter

    /// Opens the database, creating or migrating it when needed.
    ///
    /// The folder of `url` should hold nothing else: file protection and the backup setting apply to all of it.
    /// Throws when the phone has not been unlocked since it was turned on.
    ///
    /// - Parameter now: Kept from the first time only, see `firstRun()`.
    public init(url: URL, now: Date = .now) throws {
        try Self.prepareFolder(url.deletingLastPathComponent())
        writer = try DatabasePool(path: url.path, configuration: Self.configuration)
        try Schema.migrator.migrate(writer)
        try writer.write { db in try Schema.markFirstRun(at: now, in: db) }
        try Self.protectFiles(of: url)
    }

    /// Empty and gone with the object. For tests and previews.
    public init(now: Date = .now) throws {
        writer = try DatabaseQueue(configuration: Self.configuration)
        try Schema.migrator.migrate(writer)
        try writer.write { db in try Schema.markFirstRun(at: now, in: db) }
    }

    /// Where the app keeps the real data. Sample data belongs in a folder of its own.
    public static var defaultURL: URL {
        .applicationSupportDirectory.appending(path: "Database/helio.sqlite")
    }

    /// When the app first ran in a version that names trainings by the hour. Older ones are the historical trainings,
    /// also when they are imported later. Erasing all data does not change it.
    public func firstRun() async throws -> Int {
        try await writer.read { db in try Int.fetchOne(db, sql: "SELECT first_run FROM kind_by_hour") ?? 0 }
    }

    /// Deletes all rows, the profile and the cursors too, and leaves an empty, usable database.
    public func eraseAllData() async throws {
        try await writer.write { db in
            for table in try Schema.dataTables(db) {
                try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)")
            }
        }
        try await writer.vacuum()
        if let pool = writer as? DatabasePool {
            // Old pages could stay readable in the write-ahead log until it is overwritten.
            _ = try await pool.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
        }
    }

    private static var configuration: Configuration {
        var configuration = Configuration()
        configuration.label = "HelioDatabase"
        // Wait for a reader or an export instead of failing at once.
        configuration.busyMode = .timeout(5)
        configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
        return configuration
    }

    private static func prepareFolder(_ folder: URL) throws {
        let attributes: [FileAttributeKey: Any] = [.protectionKey: fileProtection]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        // SQLite creates its -wal and -shm files later; they inherit the protection of the folder.
        try FileManager.default.setAttributes(attributes, ofItemAtPath: folder.path)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = !isIncludedInBackup
        try folder.setResourceValues(values)
    }

    private static func protectFiles(of url: URL) throws {
        for path in ["", "-wal", "-shm"].map({ url.path + $0 }) where FileManager.default.fileExists(atPath: path) {
            try FileManager.default.setAttributes([.protectionKey: fileProtection], ofItemAtPath: path)
        }
    }
}
