import Foundation
import HelioProtocol

/// Fetches types one after another and saves them raw. Remembers how far it got, so it can go on in the next
/// session after a lost link.
actor HistoryDump {
    private struct Progress {
        var cursor: Int
        var chunks = 0
    }

    private let types: [HistoryType]
    private let start: Int
    private let folder: DumpFolder
    private let now: @Sendable () -> Date
    private let output: @Sendable (String) -> Void
    private var progress: [HistoryType: Progress] = [:]
    /// Types that need no more fetching, with how it ended.
    private(set) var outcomes: [HistoryType: String] = [:]
    private(set) var failures = 0

    init(
        types: [HistoryType], since start: Int, folder: DumpFolder, now: @escaping @Sendable () -> Date = { .now },
        output: @escaping @Sendable (String) -> Void
    ) {
        self.types = types
        self.start = start
        self.folder = folder
        self.now = now
        self.output = output
    }

    func run(with client: HistoryClient) async throws {
        for type in types where outcomes[type] == nil {
            do {
                let cursor = progress[type]?.cursor ?? start
                let result = try await client.fetch(type, since: cursor) { chunk in
                    try await self.accept(chunk, from: client)
                }
                outcomes[type] = "\(result.end)"
            } catch let error as HistoryError {
                // This type only; the link is fine.
                outcomes[type] = "failed: \(error)"
                failures += 1
            }
            output("\(type.rawValue) \(type.name): \(progress[type]?.chunks ?? 0) chunks, \(outcomes[type] ?? "")")
        }
    }

    private func accept(_ chunk: HistoryChunk, from client: HistoryClient) async throws -> Int? {
        let askedFrom = progress[chunk.type]?.cursor ?? start
        if chunk.type == .workoutSummary {
            // The strap finds a detail by the cursor of its summary. Before the cursor moves, so that a lost link
            // asks for both again.
            do {
                if let detail = try await client.fetchChunk(.workoutDetail, since: askedFrom) { try save(detail) }
            } catch let error as HistoryError {
                output("\(HistoryType.workoutDetail.rawValue) workout detail failed: \(error)")
                failures += 1
            }
        }
        try save(chunk)
        let next = ParsedChunk(chunk, now: now()).nextCursor
        if let next, next > askedFrom { progress[chunk.type]?.cursor = next }
        return next
    }

    private func save(_ chunk: HistoryChunk) throws {
        let index = progress[chunk.type]?.chunks ?? 0
        try folder.save(chunk, index: index, fetched: now())
        progress[chunk.type, default: Progress(cursor: start)].chunks = index + 1
    }
}
