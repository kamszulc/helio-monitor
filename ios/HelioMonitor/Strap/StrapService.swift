import BackgroundTasks
import HelioBLE
import HelioProtocol
import HelioStore
import HelioSync
import Observation
import UIKit

/// The app's one connection to the strap, in the foreground and in the background.
///
/// Once started it stays connected, or keeps a connection pending until the strap is back in range, and syncs when
/// `SyncLoop` says so. iOS wakes the app for Bluetooth events, and starts it again after ending it for memory, but
/// not after the user closed it with a swipe.
@MainActor @Observable final class StrapService {
    enum State: Equatable {
        /// Not started, stopped with `stop()`, or released by the user.
        case off
        case noKey
        /// The phone was not unlocked since it was turned on. Starts by itself after the unlock.
        case waitingForUnlock
        /// Connected or trying to be; details are in `bluetooth`.
        case running
        /// The strap has another key. Only a new key or `syncNow()` tries again.
        case wrongKey
        /// Trying again without the user makes no sense, for example no permission. `start()` tries again.
        case failed
    }

    static let shared = StrapService()
    nonisolated static let refreshTaskID = AppIdentifiers.current.refreshTask
    /// Must never change: iOS finds the connections of an earlier launch by it.
    private static let restoreIdentifier = AppIdentifiers.current.strapRestore
    /// iOS gives a refresh about 30 s.
    private static let refreshLimit: Duration = .seconds(25)

    private(set) var state = State.off
    private(set) var bluetooth = BluetoothStatus.disconnected
    /// Nil when no sync runs.
    private(set) var progress: SyncProgress?
    private(set) var isSyncing = false
    private(set) var lastReport: SyncReport?
    /// Syncs that tried every type since launch. Tells a finished sync from an interrupted one.
    private(set) var finishedSyncs = 0
    /// Why `state` is `failed`, `waitingForUnlock` or `wrongKey`.
    private(set) var failure: (any Error)?
    /// The connected and authenticated session, for live heart rate, battery and firmware. It ends with the link;
    /// then a new one appears here.
    private(set) var session: StrapSession?
    /// Nil until `sharedDatabase()` or `start()` opened it.
    private(set) var database: HelioDatabase?

    let log: ConnectionLog
    let reminder: SyncReminder
    private let keyStore: any KeyStoring
    private let defaults: UserDefaults
    private let openDatabase: () throws -> HelioDatabase
    @ObservationIgnored private var transport: BluetoothTransport?
    @ObservationIgnored private var loop: SyncLoop?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var observers: [Task<Void, Never>] = []
    @ObservationIgnored private var backgroundTime = UIBackgroundTaskIdentifier.invalid

    init(
        keyStore: any KeyStoring = KeychainKeyStore(), reminder: SyncReminder = SyncReminder(),
        defaults: UserDefaults = .standard,
        log: ConnectionLog = ConnectionLog(limit: 2_000, file: ConnectionLog.defaultFile),
        openDatabase: @escaping () throws -> HelioDatabase = { try HelioDatabase(url: HelioDatabase.defaultURL) }
    ) {
        self.keyStore = keyStore
        self.reminder = reminder
        self.defaults = defaults
        self.log = log
        self.openDatabase = openDatabase
    }

    // MARK: - Starting and stopping

    /// The user let another app use the strap. Stored, because iOS may end this app and start it again by itself.
    private var isReleased: Bool {
        get { defaults.bool(forKey: "strapReleased") }
        set { defaults.set(newValue, forKey: "strapReleased") }
    }

    /// Call at every launch, also in the background: iOS hands over restored connections only then. Without a key
    /// it does nothing, so the Bluetooth question does not appear before the setup. A strap the user released stays
    /// released.
    func start() {
        guard running == nil, state != .wrongKey else { return }
        let key: AuthKey
        let database: HelioDatabase
        do {
            guard let stored = try keyStore.load() else {
                state = .noKey
                return
            }
            key = stored
            database = try sharedDatabase()
        } catch {
            log.append("could not start: \(type(of: error))")
            failure = error
            state = UIApplication.shared.isProtectedDataAvailable ? .failed : .waitingForUnlock
            return
        }
        guard !isReleased else {
            state = .off
            failure = nil
            return
        }
        state = .running
        failure = nil

        let append: @Sendable (String) -> Void = { [log] in log.append($0) }
        let transport = self.transport ?? makeTransport()
        let loop = self.loop ?? makeLoop(database, append)
        var timeouts = StrapSession.Timeouts()
        // The transport waits for the strap as long as needed.
        timeouts.connect = nil
        let connector = StrapConnector(
            transport: transport, authKey: key, policy: .background, sessionTimeouts: timeouts, log: append)
        running = Task { [weak self] in
            // Results may be missing after a sync that iOS cut off. Not first, because iOS hands over restored
            // connections only once the transport starts.
            async let results: Void? = try? database.updateDailyResults()
            var failure: (any Error)?
            do {
                try await connector.run { [weak self] session in
                    await self?.use(session)
                    defer { Task { [weak self] in await self?.drop(session) } }
                    try await loop.run(with: session)
                }
            } catch {
                failure = error
            }
            _ = await results
            self?.ended(failure)
        }
    }

    /// `start()` for wake-ups by iOS, which do not undo `stop()`.
    func resume() { if state != .off { start() } }

    /// The real database, opened once for the sync and the screens. Works without a key.
    func sharedDatabase() throws -> HelioDatabase {
        if let database { return database }
        let opened = try openDatabase()
        database = opened
        return opened
    }

    /// Disconnects and stays off until `start()`. Returns when nothing writes to the database anymore; needed before
    /// `HelioDatabase.eraseAllData()`.
    func stop() async {
        let task = running
        task?.cancel()
        await task?.value
        // `start()` may have been called while waiting.
        if running == nil { state = .off }
    }

    /// Disconnects, for example to let Zepp use the strap. Only `syncNow()` or `setKey(_:)` connects again, also
    /// after the app was ended.
    func release() async {
        isReleased = true
        await stop()
    }

    /// Saves the key and starts anew with it, with any strap. When the key cannot be saved, nothing changes.
    func setKey(_ key: AuthKey) async throws {
        try keyStore.save(key)
        isReleased = false
        await stop()
        await forgetStrap()
        start()
    }

    /// Stops and forgets the key and the strap. The data stays.
    func removeKey() async throws {
        await stop()
        try keyStore.delete()
        isReleased = false
        await forgetStrap()
        state = .noKey
    }

    /// Also without a connection since launch: the strap is remembered between launches.
    private func forgetStrap() async { await (transport ?? makeTransport()).forgetStrap() }

    /// Syncs now, or as soon as the strap is connected. Only for a wish of the user: it takes back a released strap.
    func syncNow() async {
        isReleased = false
        if state == .wrongKey { state = .off }
        start()
        await loop?.syncNow()
    }

    private func ended(_ error: (any Error)?) {
        running = nil
        session = nil
        failure = error is CancellationError ? nil : error
        switch error {
        case nil, is CancellationError: state = .off
        case StrapError.wrongKey?: state = .wrongKey
        default: state = .failed
        }
        if let error, !(error is CancellationError) { log.append("stopped: \(error)") }
    }

    // MARK: - Parts

    private func makeTransport() -> BluetoothTransport {
        let transport = BluetoothTransport(
            waitsForRememberedStrap: true, restoreIdentifier: Self.restoreIdentifier,
            log: { [log] in log.append($0) })
        self.transport = transport
        observers.append(
            Task { [weak self] in
                for await status in await transport.statuses() { self?.bluetooth = status }
            })
        return transport
    }

    private func makeLoop(_ database: HelioDatabase, _ append: @escaping @Sendable (String) -> Void) -> SyncLoop {
        let (events, continuation) = AsyncStream<SyncEvent>.makeStream()
        let loop = SyncLoop(database: database, log: append) { continuation.yield($0) }
        self.loop = loop
        observers.append(
            Task { [weak self] in
                for await event in events { await self?.handle(event) }
            })
        return loop
    }

    private func use(_ session: StrapSession) { self.session = session }
    private func drop(_ session: StrapSession) { if self.session === session { self.session = nil } }

    // MARK: - Syncs

    private func handle(_ event: SyncEvent) async {
        switch event {
        case .started:
            if UIApplication.shared.applicationState == .background { log.append("this sync is in the background") }
            isSyncing = true
            holdBackgroundTime()
        case .progress(let progress): self.progress = progress
        case .finished(let report):
            lastReport = report
            finishedSyncs += 1
            await syncEnded()
        case .interrupted: await syncEnded()
        }
    }

    private func syncEnded() async {
        isSyncing = false
        progress = nil
        if let database {
            do {
                try await reminder.update(lastSync: SyncReminder.lastRead(in: database.syncStates()))
            } catch {
                log.append("could not schedule the reminder: \(type(of: error))")
            }
        }
        releaseBackgroundTime()
    }

    /// Some 30 s instead of 10 s to finish a sync. When they are over it is not stopped: iOS keeps waking the app
    /// as long as the strap sends, every chunk is stored with its cursor, and the next sync goes on from there.
    private func holdBackgroundTime() {
        guard backgroundTime == .invalid else { return }
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "sync") { [weak self] in
            MainActor.assumeIsolated {
                self?.log.append("background time is over")
                self?.releaseBackgroundTime()
            }
        }
    }

    private func releaseBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    /// Turns the reminder on. False when the user does not allow notifications.
    func enableReminder() async throws -> Bool {
        let states = try await database?.syncStates() ?? [:]
        return try await reminder.enable(lastSync: SyncReminder.lastRead(in: states))
    }

    // MARK: - BGAppRefreshTask

    /// Asks iOS for a chance to run in an hour or later; iOS picks the time.
    func scheduleRefresh() {
        guard state == .running || state == .waitingForUnlock || state == .failed else {
            // One asked for earlier would connect again to a strap the user released since.
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Always on the simulator; on the phone when the user turned background refresh off.
            log.append("no background refresh: \((error as NSError).code)")
        }
    }

    /// Being awake is enough for `StrapConnector` and `SyncLoop` to go on, so this only keeps the app running until
    /// nothing is left to do. Ends early when iOS cancels its task; the sync itself is not cancelled.
    func refresh() async {
        log.append("background refresh")
        resume()
        scheduleRefresh()
        let clock = ContinuousClock()
        let end = clock.now + Self.refreshLimit
        while state == .running, clock.now < end, !Task.isCancelled {
            if let loop, await !loop.isDue, await !loop.isSyncing { break }
            try? await clock.sleep(for: .milliseconds(500))
        }
    }
}
