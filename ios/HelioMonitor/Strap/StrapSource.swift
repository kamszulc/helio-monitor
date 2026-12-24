import Foundation
import HelioBLE
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import Observation

/// What the strap last said about itself, and when. Nil: it did not say.
struct StrapReading: Equatable, Codable, Sendable {
    var batteryLevel: Int?
    var isCharging: Bool?
    var firmware: String?
    var date: Date
}

/// What `StrapModel` needs from `StrapService`, so that sample data and tests can stand in for it.
@MainActor protocol StrapSource: AnyObject {
    var state: StrapService.State { get }
    var bluetooth: BluetoothStatus { get }
    /// The strap accepted the key and the link is up.
    var isConnected: Bool { get }
    var isSyncing: Bool { get }
    var progress: SyncProgress? { get }
    var lastReport: SyncReport? { get }
    var finishedSyncs: Int { get }
    var failure: (any Error)? { get }
    var log: ConnectionLog { get }

    /// Nil without a connection.
    func readStrap() async -> StrapReading?
    /// Measures until its last consumer is cancelled: "Dziś" and a workout can listen at the same time. Nil without a
    /// connection.
    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>?
    /// The list as it is on the strap now. Throws `StrapError.notConnected` without a connection.
    func alarms() async throws -> AlarmList
    /// Returns the list read from the strap after the change.
    func change(_ change: AlarmChange) async throws -> AlarmList
    /// An element each time the strap changes its alarms by itself. Nil without a connection.
    func alarmChanges() async -> AsyncThrowingStream<Void, any Error>?
    /// Replaces the key and connects to any strap that accepts it. When it throws, the old key still works.
    func setKey(_ key: AuthKey) async throws
    func removeKey() async throws
    func syncNow() async
    func stop() async
    /// Disconnects until `syncNow()` or `setKey(_:)`, also across launches.
    func release() async
}

extension StrapSource {
    /// Enough for stand-ins, which do not outlive the app.
    func release() async { await stop() }
    func alarms() async throws -> AlarmList { throw StrapError.notConnected }
    func change(_ change: AlarmChange) async throws -> AlarmList { throw StrapError.notConnected }
    func alarmChanges() async -> AsyncThrowingStream<Void, any Error>? { nil }
}

extension StrapService: StrapSource {
    var isConnected: Bool { session != nil }

    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? { await session?.liveHeartRate() }

    func alarms() async throws -> AlarmList {
        guard let session else { throw StrapError.notConnected }
        return try await session.readAlarms()
    }

    func change(_ change: AlarmChange) async throws -> AlarmList {
        guard let session else { throw StrapError.notConnected }
        return try await session.change(change)
    }

    func alarmChanges() async -> AsyncThrowingStream<Void, any Error>? { await session?.alarmChanges() }

    func readStrap() async -> StrapReading? {
        guard let session else { return nil }
        let battery = try? await session.readBattery()
        let firmware = try? await session.readFirmwareVersion()
        guard battery != nil || firmware != nil else { return nil }
        return StrapReading(
            batteryLevel: battery?.level, isCharging: battery?.isCharging, firmware: firmware, date: .now)
    }
}

/// Plays the strap of the sample data.
@MainActor @Observable
final class DemoStrap: StrapSource {
    let state = StrapService.State.running
    let log = ConnectionLog()
    let failure: (any Error)? = nil
    private(set) var isSyncing = false
    private(set) var progress: SyncProgress?
    private(set) var lastReport: SyncReport?
    private(set) var finishedSyncs = 0
    private let data: AppData
    private let demo: DemoData
    private var alarmList: AlarmList
    @ObservationIgnored private var sync: Task<Void, Never>?

    init(_ data: AppData, demo: DemoData) {
        self.data = data
        self.demo = demo
        alarmList = demo.alarms
    }

    var isConnected: Bool { demo.isStrapNearby }
    var bluetooth: BluetoothStatus { isConnected ? .connected : .notFound }

    func readStrap() async -> StrapReading? { isConnected ? demo.reading(at: data.now) : nil }
    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? {
        isConnected ? demo.liveHeartRate() : nil
    }
    func alarms() async throws -> AlarmList {
        guard isConnected else { throw StrapError.notConnected }
        return alarmList
    }
    func change(_ change: AlarmChange) async throws -> AlarmList {
        guard isConnected else { throw StrapError.notConnected }
        try? await Task.sleep(for: .milliseconds(400))
        try alarmList.apply(change)
        return alarmList
    }
    func setKey(_ key: AuthKey) async throws {}
    func removeKey() async throws {}

    func syncNow() async {
        guard isConnected, sync == nil else { return }
        isSyncing = true
        let (steps, output) = AsyncStream.makeStream(of: SyncProgress.self)
        sync = Task { [data, demo] in
            async let report = Self.run(demo, data, output)
            for await step in steps { progress = step }
            if let report = try? await report {
                lastReport = report
                finishedSyncs += 1
            }
            isSyncing = false
            progress = nil
            sync = nil
        }
    }

    func stop() async {
        sync?.cancel()
        await sync?.value
    }

    private nonisolated static func run(
        _ demo: DemoData, _ data: AppData, _ output: AsyncStream<SyncProgress>.Continuation
    ) async throws -> SyncReport {
        defer { output.finish() }
        return try await demo.sync(data.database, at: data.now) { output.yield($0) }
    }
}

extension DemoData {
    func reading(at date: Date) -> StrapReading {
        StrapReading(batteryLevel: battery.level, isCharging: battery.isCharging, firmware: firmware, date: date)
    }
}
