import CoreBluetooth
import Foundation
import HelioBLE
import HelioProtocol

enum Probe {
    /// Attempts at a connection before giving up. A rejected key is never tried again.
    private static let maximumFailures = 3

    /// Hides anything as long as a key, whatever it is.
    static func masked(_ text: String) -> String { text.replacing(/[0-9A-Fa-f]{14,}/, with: "[hidden]") }

    @Sendable static func print(_ text: String) {
        FileHandle.standardOutput.write(Data((masked(text) + "\n").utf8))
    }

    @Sendable static func log(_ text: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        FileHandle.standardError.write(Data((masked("\(time) \(text)") + "\n").utf8))
    }

    /// The exit code: 0 done, 1 failed, 2 wrong arguments, 3 key file, 4 no Bluetooth permission, 5 key rejected.
    static func run(_ arguments: [String]) async -> Int32 {
        do {
            try await run(try ProbeCommand(arguments))
            return 0
        } catch let error as ProbeCommand.UsageError {
            log(error.text)
            print(ProbeCommand.usage)
            return 2
        } catch {
            log("\(error)")
            return exitCode(for: error, permission: CBManager.authorization)
        }
    }

    static func exitCode(for error: any Error, permission: CBManagerAuthorization) -> Int32 {
        switch error {
        case is KeyFile.Problem: return 3
        case StrapError.wrongKey: return 5
        case is BluetoothError, is ScanStuck, StrapError.timeout(.connecting): break
        default: return 1
        }
        // While the question is on screen the search only ends with a timeout.
        guard permission != .allowedAlways else { return 1 }
        log(
            permission == .notDetermined
                ? "macOS asks whether Helio Probe may use Bluetooth. Click Allow and try again."
                : "No Bluetooth permission: System Settings > Privacy & Security > Bluetooth > Helio Probe")
        return 4
    }

    private struct ScanStuck: Error, CustomStringConvertible {
        let description = "Bluetooth did not get ready"
    }

    private static func run(_ command: ProbeCommand) async throws {
        switch command {
        case .permission:
            let state =
                switch CBManager.authorization {
                case .notDetermined: "not asked yet"
                case .restricted: "restricted"
                case .denied: "denied"
                case .allowedAlways: "allowed"
                @unknown default: "unknown"
                }
            print("Bluetooth permission: \(state)")
        case .scan(let seconds): try await scan(seconds)
        case .info: try await withSession(info)
        case .alarms(let showsValues): try await withSession { try await alarms($0, showsValues: showsValues) }
        case .live(let seconds, let showsValues):
            try await withSession { try await live($0, seconds: seconds, showsValues: showsValues) }
        case .fetch(let types, let days, let path):
            // The key first: without it an empty folder would be left behind.
            _ = try KeyFile.load()
            let folder = try DumpFolder(new: path)
            let dump = HistoryDump(
                types: types ?? HistoryType.readByTheApp, since: Int(Date.now.timeIntervalSince1970) - days * 86_400,
                folder: folder, output: print)
            try await withSession { try await dump.run(with: HistoryClient(session: $0, log: log)) }
            try inspect(folder)
        case .inspect(let path): try inspect(DumpFolder(existing: path))
        case .compare(let old, let new): try compare(DumpFolder(existing: old), DumpFolder(existing: new))
        }
    }

    // MARK: - With the strap

    private static func withSession(_ work: @escaping @Sendable (StrapSession) async throws -> Void) async throws {
        let key = try KeyFile.load()
        var policy = StrapConnector.RetryPolicy()
        policy.maximumFailures = maximumFailures
        let connector = StrapConnector(
            transport: BluetoothTransport(log: log), authKey: key, policy: policy, log: log)
        try await connector.run(work)
    }

    private static func scan(_ seconds: Int) async throws {
        let transport = BluetoothTransport(log: log)
        let straps = try await withThrowingTaskGroup(of: [StrapSighting].self) { group in
            group.addTask { try await transport.scan(for: .seconds(seconds)) }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds + 60))
                throw ScanStuck()
            }
            defer { group.cancelAll() }
            return try await group.next() ?? []
        }
        print("straps: \(straps.count)")
        for strap in straps {
            print(
                "signal \(strap.signal.map(String.init) ?? "-") dBm, advertisements \(strap.advertisements), "
                    + "FEE0 advertised: \(strap.advertisesMainService), remembered: \(strap.isRemembered), "
                    + "connected to this Mac: \(strap.isConnectedToSystem)")
        }
    }

    @Sendable static func info(_ session: StrapSession) async throws {
        print("firmware: \(try await session.readFirmwareVersion() ?? "-")")
        if let version = await session.version {
            print("channel version: \(version.version), encryption: \(version.encryptionEnabled)")
        }
        let battery = try await session.readBattery()
        print(
            "battery: \(battery.level.map(String.init) ?? "-") %, charging: \(battery.isCharging.map(String.init) ?? "-")"
        )
        do {
            let history = try await HistoryClient(session: session, log: log).queryVersion()
            let types = history.supportedTypes.map { $0.map(\.rawValue).sorted() }
            print("history version: \(history.version), types: \(types.map { "\($0)" } ?? "-")")
            if let types {
                let missing = HistoryType.readByTheApp.map(\.rawValue).filter { !types.contains($0) }
                print("read by the app, but not offered: \(missing)")
            }
        } catch let error as HistoryError {
            print("history version: \(error)")
        }
    }

    @Sendable static func alarms(_ session: StrapSession, showsValues: Bool) async throws {
        let capabilities = try await session.readAlarmCapabilities()
        print("alarms version: \(capabilities.version), limit: \(capabilities.limit), names: \(capabilities.hasTitles)")
        let alarms = try await session.readAlarms().alarms
        print(
            "alarms: \(alarms.count), on: \(alarms.count(where: \.isEnabled)), once: \(alarms.count(where: \.ringsOnce))"
        )
        guard showsValues else { return }
        for alarm in alarms {
            let time = String(format: "%02d:%02d", alarm.hour, alarm.minute)
            print("#\(alarm.id) \(time), \(alarm.isEnabled ? "on" : "off"), days: \(alarm.daysText)")
        }
    }

    @Sendable static func live(
        _ session: StrapSession, seconds: Int, showsValues: Bool, listening: Duration = .seconds(5)
    ) async throws {
        let start = Date.now
        let samples = try await collect(await session.liveHeartRate(), for: .seconds(seconds))
        print(LiveReport(samples, start: start, end: .now).line)
        if showsValues {
            print("values: " + samples.map { $0.bpm.map(String.init) ?? "-" }.joined(separator: " "))
        }
        // The stop commands go out after the stream ended.
        try await Task.sleep(for: listening / 2)
        let late = try await collect(await session.messages(on: heartRateEndpoint), for: listening)
        print("messages after the stop command: \(late.count)")

        let steps = try await collect(await session.liveSteps(), for: listening * 2, atMost: 1)
        let hasDistance = steps.first?.distanceMeters != nil
        print("live steps: \(steps.isEmpty ? "no answer" : "answered"), with distance: \(hasDistance)")
    }

    private static let heartRateEndpoint: UInt16 = 0x0048

    // MARK: - Without the strap

    private static func inspect(_ folder: DumpFolder) throws {
        for type in try folder.types() {
            print(TypeReport(type: type, entries: try folder.entries(of: type)).line(now: .now))
        }
        let types = try folder.types()
        if types.contains(.sleep) {
            let records = try folder.entries(of: .sleep).flatMap { entry -> [SleepRecord] in
                guard case .sleep(let records) = HealthParser.parse(entry.chunk, now: entry.fetched).records else {
                    return []
                }
                return records
            }
            print(SleepCheck(records).line)
        }
        if types.contains(.workoutSummary) {
            let details = types.contains(.workoutDetail) ? try folder.entries(of: .workoutDetail) : []
            let summaries = try folder.entries(of: .workoutSummary)
            print(WorkoutCheck(summaries: summaries.map(\.chunk), details: details.map(\.chunk)).line)
        }
        guard types.contains(.stressAllDay) else { return }
        let activity = types.contains(.activity) ? try folder.entries(of: .activity).map(\.chunk) : []
        let stress = try folder.entries(of: .stressAllDay)
        print(StressZeros(stress: stress.map(\.chunk), activity: activity, now: stress.last?.fetched ?? .now).line)
    }

    private static func compare(_ old: DumpFolder, _ new: DumpFolder) throws {
        let newTypes = try new.types()
        for type in try old.types() {
            let later = newTypes.contains(type) ? try new.entries(of: type).map(\.chunk) : []
            let comparison = Comparison(old: try old.entries(of: type).map(\.chunk), new: later)
            print("\(type.rawValue) \(type.name): \(comparison.line)")
        }
    }
}

extension StrapAlarm {
    fileprivate var daysText: String {
        if followsWorkdayCalendar { return "working days" }
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        return ringsOnce
            ? "once" : names.indices.filter { days.contains(.day($0)) }.map { names[$0] }.joined(separator: " ")
    }
}
