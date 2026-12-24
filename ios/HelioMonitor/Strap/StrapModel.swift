import Foundation
import HelioBLE
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import Observation

/// `StrapService` in the words of the screens: one problem with one piece of advice, a progress that never goes
/// back, and `dataVersion`, which changes whenever stored data may have changed.
@MainActor @Observable
final class StrapModel {
    /// Why the strap cannot be read. Stays while the service keeps trying, so that the advice does not flicker.
    private(set) var problem: StrapProblem?
    /// Of the first or the current sync, 0...1. An interrupted sync goes on from here.
    private(set) var progress = 0.0
    private(set) var reading: StrapReading?
    /// When everything the strap offers was last read to its end.
    private(set) var lastSync: Date?
    /// Screens with stored data reload it when this changes: `.task(id: strap.dataVersion)`.
    private(set) var dataVersion = 0
    /// The user asked for a sync and it has not started yet.
    private(set) var isWaitingToSync = false
    /// The strap is looked for, and `patience` is not over yet.
    private(set) var isSearching = false
    /// A sync as last seen here. It ends together with the start of the reload, not before.
    private var isSeenSyncing = false
    /// Daily results being worked out after a sync, a launch or a return to the app.
    private var reloads = 0
    private var isReadingStrap = false
    let alarms: AlarmModel

    private let source: any StrapSource
    private let database: HelioDatabase
    private let readings: ReadingStore?
    private let now: @Sendable () -> Date
    /// How long the strap may stay silent before the user learns that it is out of reach. A remembered strap is
    /// waited for without end, so the service itself never says so.
    private let patience: Duration
    @ObservationIgnored private var seen: Snapshot?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var silence: Task<Void, Never>?

    /// - Parameter readings: Keeps the last battery reading between launches; nil to forget it. The same for the alarms.
    init(
        source: any StrapSource, database: HelioDatabase, readings: ReadingStore? = nil, reading: StrapReading? = nil,
        alarms: AlarmModel.Known? = nil, patience: Duration = .seconds(20),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.source = source
        self.database = database
        self.readings = readings
        self.now = now
        self.patience = patience
        self.reading = reading ?? readings?.load()
        self.alarms = AlarmModel(
            source: source, store: readings.map { AlarmStore(defaults: $0.defaults) }, known: alarms, now: now)
        apply(Snapshot(source))
        watch = Task { [weak self] in
            for await snapshot in Observations({ Snapshot(source) }) {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
    }

    isolated deinit {
        watch?.cancel()
        silence?.cancel()
    }

    var hasKey: Bool { source.state != .noKey }
    var isConnected: Bool { source.isConnected }
    var isSyncing: Bool { source.isSyncing }
    /// A value that is not there can still arrive. Only after that may a screen say that there is no data
    /// (`MissingValue`). Ends with the sync, with a problem, or when `patience` for the strap is over.
    var isAwaitingData: Bool {
        isSyncing || isSeenSyncing || isWaitingToSync || reloads > 0 || (isSearching && problem == nil)
    }
    /// The same for battery and firmware.
    var isAwaitingReading: Bool { isAwaitingData || isReadingStrap }
    /// Nothing connects by itself, because the user released the strap.
    var isOff: Bool { source.state == .off }
    var log: ConnectionLog { source.log }

    /// What is going on, for a button or a headline. Nil when nothing is.
    var activity: String? {
        if isSyncing {
            guard let progress = source.progress else { return localized(.Strap.syncStarting) }
            return progress.type.map { localized(.Strap.syncLoading(what: $0.title)) }
                ?? localized(.Strap.syncComputing)
        }
        if isConnected { return isWaitingToSync ? localized(.Strap.syncStarting) : nil }
        guard source.state == .running, source.bluetooth != .bluetoothOff else { return nil }
        return source.bluetooth == .connecting || source.bluetooth == .connected
            ? BluetoothStatus.connecting.title : BluetoothStatus.searching.title
    }

    /// The state of the link in a word or two.
    var connectionTitle: String {
        if isConnected { return BluetoothStatus.connected.title }
        if case .link(let status)? = problem { return status.title }
        return problem == nil && source.state == .running
            ? BluetoothStatus.searching.title : localized(.Strap.disconnected)
    }

    // MARK: - Commands

    /// Connects when needed, at once instead of after the pause of the service.
    func sync() async {
        problem = nil
        isWaitingToSync = true
        if !source.isConnected { await source.stop() }
        await source.syncNow()
        // Bluetooth that is still off changes nothing the source would report.
        if source.bluetooth == .bluetoothOff { reapply() }
        if seen?.isConnected != true { waitInSilence() }
    }

    /// Leaves the connection as it is: without one, the sync comes with the next.
    func requestSync() async {
        if source.state == .running { await source.syncNow() }
    }

    /// For pulling down a screen: returns when the sync has ended or could not start. Cancelling only ends the
    /// waiting.
    func syncToEnd() async {
        await Task { await sync() }.value
        while isWaitingToSync || isSyncing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Runs, and costs battery of the strap, until its consumer is cancelled. Nil without a connection.
    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? { await source.liveHeartRate() }

    /// Saves the key and connects with it. Any strap may answer, because the key can belong to a new one. When it
    /// cannot be saved, the old key and the connection stay.
    func setKey(_ key: AuthKey) async {
        do {
            try await source.setKey(key)
            // The key can belong to another strap.
            alarms.forget()
            problem = nil
            waitInSilence()
        } catch {
            problem = .keychain
        }
    }

    func removeKey() async {
        do {
            try await source.removeKey()
            alarms.forget()
            problem = nil
        } catch {
            problem = .keychain
        }
    }

    /// Lets another app, such as Zepp, use the strap until the user syncs or enters a key.
    func disconnect() async {
        isWaitingToSync = false
        isSearching = false
        await source.release()
        problem = nil
    }

    // MARK: - Stored data

    /// Reads again what may have changed: at launch, when the app comes back, after a sync.
    func refresh() async {
        reloads += 1
        await reload()
        reloads -= 1
        await updateReading()
    }

    /// Counted before it starts, so that no screen sees a gap between a sync and its results.
    private func reloadInBackground() {
        reloads += 1
        Task {
            await reload()
            reloads -= 1
            await updateReading()
        }
    }

    private func reload() async {
        do {
            try await database.updateDailyResults(now: now())
        } catch {
            log.append("no daily results: \(type(of: error))")
        }
        do {
            try await database.updateKinds(now: now())
        } catch {
            log.append("no kinds of trainings: \(type(of: error))")
        }
        lastSync = try? await database.lastCompleteSync()
        dataVersion += 1
    }

    func save(_ profile: UserProfile) async throws {
        try await database.save(profile)
        await refresh()
    }

    /// Removes the measurements, the profile and the log, and the key too when asked to. Leaves the strap
    /// disconnected.
    func erase(includingKey: Bool) async throws {
        isWaitingToSync = false
        await source.stop()
        try await database.eraseAllData()
        if includingKey { try await source.removeKey() }
        log.clear()
        reading = nil
        readings?.save(nil)
        alarms.forget()
        problem = nil
        progress = 0
        lastSync = nil
        dataVersion += 1
    }

    private func updateReading() async {
        isReadingStrap = source.isConnected
        defer { isReadingStrap = false }
        guard let new = await source.readStrap() else { return }
        reading = new
        readings?.save(new)
    }

    // MARK: - Following the source

    private struct Snapshot: Equatable, Sendable {
        let state: StrapService.State
        let bluetooth: BluetoothStatus
        let isConnected: Bool
        let isSyncing: Bool
        let fraction: Double?
        let finishedSyncs: Int

        @MainActor init(_ source: any StrapSource) {
            state = source.state
            bluetooth = source.bluetooth
            isConnected = source.isConnected
            isSyncing = source.isSyncing
            fraction = source.progress?.fraction
            finishedSyncs = source.finishedSyncs
        }
    }

    private func apply(_ new: Snapshot) {
        let old = seen
        seen = new
        guard new != old else { return }
        updateProblem(from: old, to: new)
        isSeenSyncing = new.isSyncing

        if new.isSyncing, old?.isSyncing != true { isWaitingToSync = false }
        if let fraction = new.fraction { progress = max(progress, fraction) }
        if new.isConnected, old?.isConnected != true { Task { await updateReading() } }

        if let old, new.finishedSyncs != old.finishedSyncs {
            progress = 0
            problem = source.lastReport.flatMap(StrapProblem.init)
            // A sync too short to be seen running also answers the request.
            isWaitingToSync = false
            reloadInBackground()
        } else if old?.isSyncing == true, !new.isSyncing {
            if new.isConnected { problem = .noHistory }
            reloadInBackground()
        }
        if problem != nil { isWaitingToSync = false }
    }

    private func reapply() {
        seen = nil
        apply(Snapshot(source))
    }

    private func updateProblem(from old: Snapshot?, to new: Snapshot) {
        switch new.state {
        case .wrongKey: problem = .wrongKey
        case .failed: problem = source.failure.map(StrapProblem.init) ?? .connectionLost
        case .waitingForUnlock: problem = .keychain
        case .off, .noKey: break
        case .running:
            if new.isConnected {
                if old?.isConnected != true { problem = nil }
            } else {
                switch new.bluetooth {
                case .bluetoothOff, .noPermission, .unsupported, .notFound, .busy: problem = .link(new.bluetooth)
                case .searching, .connecting, .connected, .disconnected:
                    let wasConnected = old?.isConnected == true
                    // Bluetooth is back: the strap gets its time again.
                    if problem == .link(.bluetoothOff) || problem == .link(.noPermission) {
                        silence?.cancel()
                        silence = nil
                    }
                    if problem == .link(.bluetoothOff) || problem == .link(.noPermission) || wasConnected
                        || old?.state != .running
                    {
                        problem = nil
                    }
                }
            }
        }
        if new.isConnected || new.state != .running {
            silence?.cancel()
            silence = nil
            isSearching = false
        } else if silence == nil {
            waitInSilence()
        }
    }

    private func waitInSilence() {
        silence?.cancel()
        isSearching = true
        silence = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self else { return }
            self.isSearching = false
            guard self.problem == nil else { return }
            self.reapply()
            guard self.problem == nil, !self.source.isConnected,
                self.source.state == .running
            else { return }
            self.problem = .link(.notFound)
            self.isWaitingToSync = false
        }
    }
}

/// The last battery level and firmware version. Neither a secret nor a measurement of the body.
struct ReadingStore {
    var defaults = UserDefaults.standard
    private static let key = "strapReading"

    func load() -> StrapReading? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(StrapReading.self, from: $0) }
    }

    func save(_ reading: StrapReading?) {
        defaults.set(reading.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }
}
