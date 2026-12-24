#if DEBUG
    import Foundation
    import HelioBLE
    import HelioDemo
    import HelioProtocol
    import HelioStore
    import HelioSync
    import Observation

    /// A strap that fails on request, for tests and screenshots: `-opaska zly-klucz`. With `-krok profil` the setup
    /// opens on that step. No Bluetooth, no Keychain, no real data; the key is never kept.
    @MainActor @Observable
    final class StrapRehearsal: StrapSource {
        enum Scenario: String, CaseIterable, Sendable {
            case accepted = "dobrze"
            case wrongKey = "zly-klucz"
            case bluetoothOff = "wylaczony-bluetooth"
            case noPermission = "brak-zgody"
            case notFound = "poza-zasiegiem"
            case busy = "zajeta"
            /// The link breaks during the first sync and the strap stays away until another try.
            case interrupted = "przerwana"
            case incomplete = "niepelna"
            /// The sync stops half way and never ends.
            case endless = "w-toku"
            /// Lies on the charger: takes the first two requests for the heart rate and sends nothing.
            case silent = "cicha"
            /// Refuses every change of an alarm.
            case noAlarms = "odmowa-alarmu"
            /// The link breaks during a change of an alarm.
            case alarmInterrupted = "przerwany-alarm"

            static var fromLaunch: Scenario? {
                UserDefaults.standard.string(forKey: "opaska").flatMap(Scenario.init)
            }
        }

        private(set) var state: StrapService.State
        private(set) var bluetooth = BluetoothStatus.disconnected
        private(set) var isConnected = false
        private(set) var isSyncing = false
        private(set) var progress: SyncProgress?
        private(set) var lastReport: SyncReport?
        private(set) var finishedSyncs = 0
        private(set) var failure: (any Error)?
        let log = ConnectionLog()

        var scenario: Scenario
        private let database: HelioDatabase
        private let pause: Duration
        @ObservationIgnored private var visit: Task<Void, Never>?
        @ObservationIgnored private var syncCount = 0
        @ObservationIgnored private var heartRateRequests = 0
        private var alarmList = DemoData(.fiveNights, now: .now).alarms

        init(_ scenario: Scenario, database: HelioDatabase, hasKey: Bool = false, pause: Duration = .seconds(1)) {
            self.scenario = scenario
            self.database = database
            self.pause = pause
            state = hasKey ? .off : .noKey
        }

        func readStrap() async -> StrapReading? {
            isConnected ? StrapReading(batteryLevel: 72, isCharging: false, firmware: "3.25.0.3", date: .now) : nil
        }

        func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? {
            guard isConnected else { return nil }
            heartRateRequests += 1
            if scenario == .silent, heartRateRequests <= 2 { return AsyncThrowingStream { _ in } }
            return DemoData(.fiveNights, now: .now).liveHeartRate()
        }

        func alarms() async throws -> AlarmList {
            guard isConnected else { throw StrapError.notConnected }
            try await Task.sleep(for: pause)
            return alarmList
        }

        func change(_ change: AlarmChange) async throws -> AlarmList {
            guard isConnected else { throw StrapError.notConnected }
            try await Task.sleep(for: pause)
            if scenario == .noAlarms { throw StrapError.rejected(endpoint: 0x000F, status: 0) }
            if scenario == .alarmInterrupted {
                await stop()
                throw StrapError.connectionLost
            }
            try alarmList.apply(change)
            return alarmList
        }

        func setKey(_ key: AuthKey) async throws {
            await stop()
            state = .off
            start()
        }

        func removeKey() async throws {
            await stop()
            state = .noKey
        }

        func syncNow() async {
            if visit == nil {
                start()
            } else if isConnected, !isSyncing {
                // Marked at once, so that a second request does not start a second sync.
                isSyncing = true
                visit = Task { try? await sync() }
            }
        }

        func stop() async {
            visit?.cancel()
            await visit?.value
            visit = nil
            isConnected = false
            isSyncing = false
            progress = nil
            if state != .noKey { state = .off }
        }

        private func start() {
            guard state != .noKey else { return }
            failure = nil
            state = .running
            bluetooth = .searching
            visit = Task { try? await play() }
        }

        private func play() async throws {
            log.append("scanning")
            try await Task.sleep(for: pause)
            switch scenario {
            case .wrongKey:
                failure = StrapError.wrongKey(AuthStatus(rawValue: 0x26))
                state = .wrongKey
                return
            case .noPermission:
                bluetooth = .noPermission
                failure = BluetoothError.noPermission
                state = .failed
                return
            case .bluetoothOff:
                bluetooth = .bluetoothOff
                return
            case .notFound:
                bluetooth = .notFound
                return
            case .busy:
                bluetooth = .busy
                return
            case .accepted, .interrupted, .incomplete, .endless, .silent, .noAlarms, .alarmInterrupted: break
            }
            bluetooth = .connecting
            try await Task.sleep(for: pause)
            bluetooth = .connected
            isConnected = true
            log.append("authenticated")
            try await sync()
        }

        private func sync() async throws {
            syncCount += 1
            isSyncing = true
            log.append("sync started")
            let types: [HistoryType] = [.activity, .sleep, .hrvRMSSD, .restingHeartRate, .workoutSummary]
            for (index, type) in types.enumerated() {
                progress = SyncProgress(
                    type: type, finishedTypes: index, typeCount: types.count, typeFraction: 0.5)
                if index == 2, scenario == .endless { try await Task.sleep(for: .seconds(86_400)) }
                if index == 2, scenario == .interrupted, syncCount == 1 {
                    log.append("link closed: The connection to the strap was lost")
                    isSyncing = false
                    progress = nil
                    isConnected = false
                    bluetooth = .notFound
                    return
                }
                try await Task.sleep(for: pause)
            }
            var outcomes = Dictionary(
                uniqueKeysWithValues: types.map { ($0, SyncReport.Outcome.done(chunks: 1, unreadable: 0)) })
            if scenario == .incomplete {
                outcomes[.sleep] = .failed(.history(.noReply))
                outcomes[.hrvRMSSD] = .failed(.history(.checksumMismatch))
            } else {
                // Only moves the time of the last sync.
                let demo = DemoData(.fiveNights, now: .now)
                _ = try await demo.sync(database, at: .now, pause: .zero) { _ in }
            }
            lastReport = SyncReport(outcomes: outcomes, isStrapClockSet: true)
            finishedSyncs += 1
            isSyncing = false
            progress = nil
        }
    }
#endif
