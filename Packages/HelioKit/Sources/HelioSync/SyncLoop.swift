import Foundation
import HelioProtocol
import HelioStore

public enum SyncEvent: Sendable {
    case started
    case progress(SyncProgress)
    /// Every type was tried and the daily results are up to date.
    case finished(SyncReport)
    /// The link broke, the task was cancelled or the strap gave no history. What was read is stored.
    case interrupted
}

/// Keeps the database up to date for as long as a session lasts: syncs when it is time, then waits. Made for
/// `StrapConnector.run`, which calls `run` again with each new session.
///
/// It needs no timer of the system. iOS suspends the app between syncs; whenever something wakes it (the strap, a
/// returning link, `BGAppRefreshTask`), a waiting time that has passed meanwhile ends at once. A sync cut off by iOS
/// loses at most one chunk, see `StrapSync`.
public actor SyncLoop {
    public struct Policy: Sendable {
        /// From the end of one sync to the start of the next. The strap keeps every type for at least 3 days.
        public var interval: Duration = .seconds(3600)
        /// The same after a sync that could not read the activity, for example while the strap charges quickly.
        public var retryInterval: Duration = .seconds(900)

        public init() {}
    }

    private let sync: StrapSync
    private let database: HelioDatabase
    private let policy: Policy
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let onEvent: @Sendable (SyncEvent) -> Void

    /// Nil until the first `run`, which takes it from the last complete sync.
    private var dueTime: Date?
    private var nap: Task<Void, any Error>?
    public private(set) var isSyncing = false

    /// - Parameter onEvent: Called in order.
    public init(
        database: HelioDatabase, policy: Policy = Policy(), clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { .now }, log: @escaping @Sendable (String) -> Void = { _ in },
        onEvent: @escaping @Sendable (SyncEvent) -> Void = { _ in }
    ) {
        self.database = database
        self.policy = policy
        self.clock = clock
        self.now = now
        self.log = log
        self.onEvent = onEvent
        sync = StrapSync(database: database, clock: clock, now: now, log: log)
    }

    /// True also before the first `run`.
    public var isDue: Bool { remainingWait <= .zero }

    /// Syncs without waiting for the next time; without a session, as soon as there is one.
    public func syncNow() {
        dueTime = .distantPast
        nap?.cancel()
    }

    /// Never returns normally: ends with the session's link or with the task.
    public func run(with session: StrapSession) async throws {
        if dueTime == nil {
            let last = try? await database.lastCompleteSync()
            // `syncNow` may have been called meanwhile.
            if dueTime == nil { dueTime = last.map { $0 + policy.interval.seconds } ?? .distantPast }
        }
        while true {
            try await waitUntilDue()
            try await syncOnce(with: session)
        }
    }

    private func syncOnce(with session: StrapSession) async throws {
        isSyncing = true
        defer { isSyncing = false }
        log("sync started")
        onEvent(.started)
        do {
            let report = try await sync.run(with: session, onProgress: { [onEvent] in onEvent(.progress($0)) })
            let isActivityRead = report.failures[.activity] == nil
            dueTime = now() + (isActivityRead ? policy.interval : policy.retryInterval).seconds
            let chunks = report.outcomes.values.reduce(0) { sum, outcome in
                if case .done(let chunks, _) = outcome { sum + chunks } else { sum }
            }
            log("sync finished: \(report.outcomes.count) types, \(chunks) chunks, \(report.failures.count) failed")
            onEvent(.finished(report))
        } catch {
            // Errors of the database could quote its contents.
            log("sync interrupted: \(error is StrapError ? "\(error)" : "\(type(of: error))")")
            await updateResults()
            onEvent(.interrupted)
            try Task.checkCancellation()
            // The strap answers, but gives no history. A new session may help, though not at once.
            if await session.isReady {
                dueTime = now() + policy.retryInterval.seconds
                try await waitUntilDue()
            }
            // Whatever the error was, `StrapConnector` should connect again.
            throw StrapError.connectionLost
        }
    }

    /// In a task of its own, because the current one may be cancelled already.
    private func updateResults() async {
        let update = Task { [database, now] in try await database.updateDailyResults(now: now()) }
        do {
            try await update.value
        } catch {
            log("sync: no daily results: \(type(of: error))")
        }
    }

    /// Never longer than the interval, also when the phone's clock was set back.
    private var remainingWait: Duration {
        guard let dueTime else { return .zero }
        return min(.seconds(max(dueTime.timeIntervalSince(now()), 0)), policy.interval)
    }

    private func waitUntilDue() async throws {
        while !isDue {
            let nap = Task { [clock, remainingWait] in try await clock.sleep(for: remainingWait) }
            self.nap = nap
            _ = await withTaskCancellationHandler {
                await nap.result
            } onCancel: {
                nap.cancel()
            }
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
    }
}

extension Duration {
    fileprivate var seconds: TimeInterval { self / .seconds(1) }
}
