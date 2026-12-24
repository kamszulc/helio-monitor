import Foundation
import HelioProtocol

/// Raw history on disk: `type-72/0000.bin` with the payload and `type-72/0000.json` with what the strap said
/// about it. This is real health data, so only the owner can open it and it never belongs in the repo.
struct DumpFolder {
    private struct Description: Codable {
        let firstRecordTime: Int
        let utcOffset: Int
        let recordSize: Int?
        /// When it was fetched; records later than that are not believed.
        let fetched: Date
    }

    struct Entry: Equatable {
        let chunk: HistoryChunk
        let fetched: Date
    }

    enum Problem: Error, Equatable, CustomStringConvertible {
        case alreadyUsed
        case notADump

        var description: String {
            switch self {
            case .alreadyUsed: "The output folder is not empty"
            case .notADump: "The folder contains no saved history"
            }
        }
    }

    private let url: URL

    init(existing path: String) throws {
        url = URL(filePath: path, directoryHint: .isDirectory)
        guard let types = try? types(), !types.isEmpty else { throw Problem.notADump }
    }

    /// Never mixes with or overwrites an earlier dump.
    init(new path: String) throws {
        url = URL(filePath: path, directoryHint: .isDirectory)
        try Self.createFolder(url)
        guard try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).isEmpty else {
            throw Problem.alreadyUsed
        }
    }

    private static func createFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func folder(of type: HistoryType) -> URL {
        url.appending(path: "type-\(type.rawValue)", directoryHint: .isDirectory)
    }

    func save(_ chunk: HistoryChunk, index: Int, fetched: Date) throws {
        let folder = folder(of: chunk.type)
        try Self.createFolder(folder)
        let description = Description(
            firstRecordTime: chunk.firstRecordTime.epochSeconds, utcOffset: chunk.firstRecordTime.utcOffset,
            recordSize: chunk.recordSize, fetched: fetched)
        let name = String(format: "%04d", index)
        for (data, ending) in [(Data(chunk.payload), "bin"), (try JSONEncoder().encode(description), "json")] {
            let path = folder.appending(path: "\(name).\(ending)").path(percentEncoded: false)
            guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    func types() throws -> [HistoryType] {
        try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))
            .compactMap { $0.hasPrefix("type-") ? UInt8($0.dropFirst(5)) : nil }
            .sorted().map(HistoryType.init)
    }

    /// In the order they were fetched.
    func entries(of type: HistoryType) throws -> [Entry] {
        let folder = folder(of: type)
        return try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasSuffix(".json") }.sorted()
            .map { name in
                let file = folder.appending(path: name)
                let description = try JSONDecoder().decode(Description.self, from: Data(contentsOf: file))
                let payload = try Data(contentsOf: file.deletingPathExtension().appendingPathExtension("bin"))
                let zone = TimeZone(secondsFromGMT: description.utcOffset) ?? .gmt
                let time = HistoryTime(epochSeconds: description.firstRecordTime, timeZone: zone)
                return Entry(
                    chunk: HistoryChunk(
                        type: type, firstRecordTime: time, payload: [UInt8](payload),
                        recordSize: description.recordSize),
                    fetched: description.fetched)
            }
    }
}
