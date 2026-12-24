import Foundation
import HelioAnalytics
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI

/// Where the screens get their data: the real database or a made-up one. Screens read it from the environment
/// and do not need to know which one it is.
struct AppData: Sendable {
    let database: HelioDatabase
    /// Nil for real data.
    let demo: DemoData?
    /// Made-up data, also without the sample data bar. Exported files have to say so.
    let isSample: Bool
    private let loadedAt = ContinuousClock.now

    /// The same database object the sync writes to.
    @MainActor static func real() throws -> AppData {
        AppData(database: try StrapService.shared.sharedDatabase(), demo: nil)
    }

    /// Lives in memory only and is gone with the last reference.
    @concurrent static func demo(_ demo: DemoData) async throws -> AppData {
        AppData(database: try await demo.makeDatabase(), demo: demo)
    }

    private init(database: HelioDatabase, demo: DemoData?, isSample: Bool = false) {
        self.database = database
        self.demo = demo
        self.isSample = isSample || demo != nil
    }

    /// Use this instead of `Date.now`: sample data takes place at its own time.
    var now: Date {
        guard let demo else { return .now }
        return demo.now.addingTimeInterval((ContinuousClock.now - loadedAt) / .seconds(1))
    }

    /// Nights stored for the last `days` calendar days. Nil when the database cannot tell.
    func nightCount(days: Int) async -> Int? {
        let calendar = Calendar(identifier: .gregorian)
        let first = calendar.date(byAdding: .day, value: 1 - days, to: now) ?? now
        let range = [first, now].map { CalendarDay(epochSeconds: Int($0.timeIntervalSince1970), timeZone: .current) }
        return try? await database.nights(in: range[0]...range[1]).count
    }
}

extension EnvironmentValues {
    /// Nil until the data is open.
    @Entry var appData: AppData?
}

#if DEBUG
    extension AppData {
        /// Five sample nights without the sample data bar, only for `StrapRehearsal`. Not synced yet.
        @concurrent static func rehearsal() async throws -> AppData {
            AppData(
                database: try await DemoData(.fiveNights, now: .now).makeDatabase(isSynced: false), demo: nil,
                isSample: true)
        }

        /// Like the real data before the first sync, in memory.
        static func empty() throws -> AppData { AppData(database: try HelioDatabase(), demo: nil) }
    }
#endif
