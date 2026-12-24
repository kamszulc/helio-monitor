import Foundation
import HelioBLE
import HelioProtocol
import HelioStore
import HelioSync
import Testing

@testable import HelioMonitor

/// The setup and the "Opaska" tab without a strap: every way the first connection can go.
@MainActor @Suite(.timeLimit(.minutes(1))) struct StrapModelTests {
    private let database: HelioDatabase
    private let key: AuthKey

    init() throws {
        database = try HelioDatabase()
        key = try AuthKey(bytes: (0..<16).map { $0 * 3 })
    }

    private func start(
        _ scenario: StrapRehearsal.Scenario, readings: ReadingStore? = nil, patience: Duration = .seconds(20)
    ) -> (StrapModel, StrapRehearsal) {
        let source = StrapRehearsal(scenario, database: database, pause: .milliseconds(5))
        return (StrapModel(source: source, database: database, readings: readings, patience: patience), source)
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func fromTheKeyToTheFirstData() async throws {
        let (strap, _) = start(.accepted)
        #expect(!strap.hasKey)
        await strap.setKey(key)
        #expect(strap.hasKey)
        await until { strap.lastSync != nil }
        #expect(strap.isConnected)
        #expect(strap.problem == nil)
        #expect(strap.reading?.batteryLevel == 72)
        #expect(strap.dataVersion > 0)
        #expect(strap.progress == 0)
    }

    @Test(arguments: [
        (StrapRehearsal.Scenario.wrongKey, StrapProblem.wrongKey),
        (.bluetoothOff, .link(.bluetoothOff)),
        (.noPermission, .link(.noPermission)),
        (.notFound, .link(.notFound)),
        (.busy, .link(.busy)),
    ])
    func everyProblemSaysWhatToDo(_ scenario: StrapRehearsal.Scenario, _ problem: StrapProblem) async throws {
        let (strap, source) = start(scenario)
        await strap.setKey(key)
        await until { strap.problem != nil }
        #expect(strap.problem == problem)
        #expect(!problem.advice.isEmpty)
        #expect(strap.lastSync == nil)

        // The user follows the advice.
        source.scenario = .accepted
        if problem == .wrongKey { await strap.setKey(key) } else { await strap.sync() }
        await until { strap.lastSync != nil }
        #expect(strap.problem == nil)
    }

    @Test func tryingAgainWithTheSameProblemShowsItAgain() async throws {
        let (strap, _) = start(.bluetoothOff)
        await strap.setKey(key)
        await until { strap.problem != nil }
        await strap.sync()
        await until { strap.problem == .link(.bluetoothOff) }
        #expect(!strap.isWaitingToSync)
    }

    @Test func anInterruptedFirstSyncGoesOn() async throws {
        let (strap, _) = start(.interrupted)
        await strap.setKey(key)
        await until { strap.problem != nil }
        #expect(strap.problem == .link(.notFound))
        #expect(strap.lastSync == nil)
        #expect(strap.progress > 0.2)
        await strap.sync()
        await until { strap.lastSync != nil }
        #expect(strap.problem == nil)
    }

    @Test(.language(.polish)) func anIncompleteSyncNamesWhatIsMissing() async throws {
        let (strap, _) = start(.incomplete)
        await strap.setKey(key)
        await until { strap.problem != nil }
        #expect(strap.problem == .incomplete([.sleep, .hrvRMSSD]))
        #expect(strap.problem?.advice.contains("sen, HRV") == true)
        #expect(strap.lastSync == nil)
    }

    /// A remembered strap is waited for without end, and without any message from the radio.
    @Test(.language(.polish)) func aSilentStrapIsOutOfReach() async throws {
        let source = StrapRehearsal(.accepted, database: database, pause: .seconds(600))
        let strap = StrapModel(source: source, database: database, patience: .milliseconds(30))
        await strap.setKey(key)
        #expect(strap.activity == "Szukam opaski")
        await until { strap.problem == .link(.notFound) }
        await strap.disconnect()
        #expect(strap.problem == nil)
        #expect(strap.connectionTitle == "Rozłączona")
    }

    // MARK: - Loading or no data

    @Test func theFirstSyncAndTheNextOneAreAwaited() async throws {
        let (strap, _) = start(.accepted)
        #expect(!strap.isAwaitingData)
        await strap.setKey(key)
        #expect(strap.isAwaitingData)
        await until { strap.lastSync != nil && !strap.isAwaitingData }
        await strap.sync()
        #expect(strap.isAwaitingData)
        await until { !strap.isAwaitingData }
        #expect(strap.problem == nil)
    }

    @Test(arguments: [StrapRehearsal.Scenario.interrupted, .notFound, .bluetoothOff, .wrongKey, .incomplete])
    func aProblemEndsTheLoading(_ scenario: StrapRehearsal.Scenario) async throws {
        let (strap, _) = start(scenario)
        await strap.setKey(key)
        await until { strap.problem != nil && !strap.isAwaitingData }
    }

    @Test func aStrapThatStaysSilentEndsTheLoading() async throws {
        let source = StrapRehearsal(.accepted, database: database, pause: .seconds(600))
        let strap = StrapModel(source: source, database: database, patience: .milliseconds(30))
        await strap.setKey(key)
        #expect(strap.isAwaitingData)
        await until { !strap.isAwaitingData }
        await strap.disconnect()
        #expect(!strap.isAwaitingData)
    }

    /// Also a type the strap does not offer is awaited only as long as the sync runs.
    @Test(.language(.polish)) func aRunningSyncIsAwaitedUntilItIsStopped() async throws {
        let (strap, _) = start(.endless)
        await strap.setKey(key)
        await until { strap.isSyncing && strap.progress > 0.2 }
        #expect(strap.isAwaitingData)
        #expect(Optional(strap).missing() == LoadingText.spoken)
        await strap.disconnect()
        await until { !strap.isAwaitingData }
        #expect(Optional(strap).missing() == "Brak danych")
    }

    @Test(arguments: [false, true]) func erasingDuringASyncLeavesNothing(_ includingKey: Bool) async throws {
        let defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
        let readings = ReadingStore(defaults: defaults)
        let (strap, source) = start(.endless, readings: readings)
        try await strap.save(UserProfile(birthYear: 1990))
        await strap.setKey(key)
        await until { strap.isSyncing && readings.load() != nil }
        try await strap.erase(includingKey: includingKey)
        #expect(!source.isSyncing)
        #expect(!source.isConnected)
        #expect(strap.hasKey != includingKey)
        #expect(try await database.profile() == nil)
        #expect(readings.load() == nil)
        #expect(strap.reading == nil)
        #expect(strap.log.entries.isEmpty)
        #expect(strap.lastSync == nil)
    }

    @Test func aNewProfileGivesNewResults() async throws {
        let (strap, _) = start(.accepted)
        let before = strap.dataVersion
        try await strap.save(UserProfile(birthYear: 1990, sex: .female))
        #expect(try await database.profile()?.birthYear == 1990)
        #expect(strap.dataVersion > before)
    }

    // MARK: - Errors

    @Test(.language(.polish)) func errorsOfTheServiceHaveTheirOwnAdvice() {
        #expect(StrapProblem(StrapError.authenticationFailed(AuthStatus(rawValue: 9))) == .rejected)
        #expect(StrapProblem(StrapError.connectionLost) == .connectionLost)
        #expect(StrapProblem(KeychainKeyStore.Failure(status: -25308)) == .keychain)
        #expect(StrapProblem(BluetoothError.unexpectedDevice) == .link(.notFound))
        #expect(StrapProblem(CocoaError(.fileWriteOutOfSpace)) == .storage)
        #expect(StrapProblem.link(.busy).advice == "Zamknij Zepp i spróbuj ponownie.")
        #expect(StrapProblem.link(.noPermission).remedy == .openSettings)
        #expect(StrapProblem.wrongKey.remedy == .enterKey)
    }

    @Test func reportsBecomeProblems() {
        func report(_ failure: SyncFailure?) -> SyncReport {
            SyncReport(
                outcomes: [.sleep: failure.map(SyncReport.Outcome.failed) ?? .done(chunks: 1, unreadable: 0)],
                isStrapClockSet: true)
        }
        #expect(StrapProblem(report(nil)) == nil)
        #expect(StrapProblem(report(.history(.refused(.fastRecharge)))) == .fastCharging)
        #expect(StrapProblem(report(.other)) == .storage)
        #expect(StrapProblem(report(.history(.noReply))) == .incomplete([.sleep]))
    }
}
