import Foundation
import os

/// The connection log shown in the app: steps and errors of `BluetoothTransport`, `StrapSession`,
/// `StrapConnector` and the sync. Those never write keys, payloads or health data. As a second line of defence,
/// long runs of hex digits are masked here. Kept in memory, in the system log and, when asked for, in a file, so
/// that what happened in the background can still be read after iOS ended the app.
public final class ConnectionLog: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let date: Date
        public let text: String
    }

    private struct State {
        var entries: [Entry] = []
        var fileEntryCount = 0
    }

    private let limit: Int
    private let file: URL?
    private let now: @Sendable () -> Date
    private let stored: OSAllocatedUnfairLock<State>
    private let logger = Logger(subsystem: AppIdentifiers.current.logSubsystem, category: "connection")

    /// - Parameter file: One JSON object per line. Reading and writing problems are ignored: the log must never be
    ///   the reason why something else fails.
    public init(limit: Int = 500, file: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.limit = limit
        self.file = file
        self.now = now
        var state = State()
        if let file, let data = try? Data(contentsOf: file) {
            // A line cut off when the app was ended is skipped.
            let entries = data.split(separator: UInt8(ascii: "\n")).compactMap {
                try? JSONDecoder().decode(Entry.self, from: $0)
            }
            state.entries = entries.suffix(limit)
            state.fileEntryCount = entries.count
        }
        stored = OSAllocatedUnfairLock(initialState: state)
    }

    /// In the app's private folder, next to the database but not in its folder.
    public static var defaultFile: URL { .applicationSupportDirectory.appending(path: "Log/connection.jsonl") }

    /// Oldest first.
    public var entries: [Entry] { stored.withLock { $0.entries } }

    public func append(_ text: String) {
        // Longer than any part of a UUID, shorter than half a key.
        let text = text.replacing(/[0-9A-Fa-f]{14,}/, with: "[hidden]")
        let entry = Entry(date: now(), text: text)
        stored.withLock { state in
            state.entries.append(entry)
            if state.entries.count > limit { state.entries.removeFirst(state.entries.count - limit) }
            // Shortening the file rewrites it, so not with every entry.
            if state.fileEntryCount >= 2 * limit || !add(entry) {
                rewrite(state.entries)
                state.fileEntryCount = state.entries.count
            } else {
                state.fileEntryCount += 1
            }
        }
        logger.info("\(text, privacy: .public)")
    }

    /// Also deletes the file.
    public func clear() {
        stored.withLock { state in
            state = State()
            if let file { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func line(_ entry: Entry) -> Data {
        var line = (try? JSONEncoder().encode(entry)) ?? Data()
        line.append(UInt8(ascii: "\n"))
        return line
    }

    /// False when there is no file to add to yet.
    private func add(_ entry: Entry) -> Bool {
        guard let file else { return true }
        guard let handle = try? FileHandle(forWritingTo: file) else {
            return FileManager.default.fileExists(atPath: file.path)
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Self.line(entry))
        return true
    }

    private func rewrite(_ entries: [Entry]) {
        guard var folder = file?.deletingLastPathComponent(), let file else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        // Readable while the phone is locked, like the database.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try? entries.reduce(into: Data()) { $0.append(Self.line($1)) }.write(to: file, options: options)
    }
}
