import Foundation
import HelioProtocol
import HelioStore
import HelioSync

extension DemoData {
    /// Looks like a sync that finds nothing new: goes through the types and moves the time of the last sync.
    /// - Parameter pause: Real time per type; shorten it in tests.
    public func sync(
        _ database: HelioDatabase, at date: Date, pause: Duration = .milliseconds(180),
        onProgress: @Sendable (SyncProgress) -> Void
    ) async throws -> SyncReport {
        guard isStrapNearby else { throw StrapError.notConnected }
        let types = DemoHistory.types
        for (index, type) in types.enumerated() {
            onProgress(SyncProgress(type: type, finishedTypes: index, typeCount: types.count, typeFraction: 0))
            try await Task.sleep(for: pause)
        }
        for type in types + [.wholeSync] { try await database.markSynced(type, at: date) }
        onProgress(SyncProgress(type: nil, finishedTypes: types.count, typeCount: types.count, typeFraction: 0))
        let outcomes = types.map { ($0, SyncReport.Outcome.done(chunks: 0, unreadable: 0)) }
        return SyncReport(outcomes: Dictionary(uniqueKeysWithValues: outcomes), isStrapClockSet: true)
    }
}
