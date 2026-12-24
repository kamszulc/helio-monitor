import HelioDemo
import HelioStore
import Observation

/// Opens the real data and decides whether the setup is still needed.
@MainActor @Observable
final class AppModel {
    enum Stage: Equatable {
        case opening
        /// The database cannot be opened, for example before the first unlock of the phone.
        case failed
        case setup
        case ready
    }

    private(set) var stage = Stage.opening
    private(set) var data: AppData?
    private(set) var strap: StrapModel?

    /// Also after a failure. Does nothing when the data is open.
    func open() async {
        guard data == nil else { return }
        #if DEBUG
            if let scenario = StrapRehearsal.Scenario.fromLaunch { return await open(scenario) }
        #endif
        do {
            let data = try AppData.real()
            let strap = StrapModel(source: StrapService.shared, database: data.database, readings: ReadingStore())
            self.data = data
            self.strap = strap
            await updateStage()
            await strap.refresh()
        } catch {
            stage = .failed
        }
    }

    /// There is no separate "setup done" flag: with a key and a profile everything else can be done in the app.
    func updateStage() async {
        guard let data, let strap else { return }
        do {
            let profile = try await data.database.profile()
            stage = strap.hasKey && profile != nil ? .ready : .setup
        } catch {
            stage = .failed
        }
    }

    func retry() async {
        if data == nil { await open() } else { await updateStage() }
    }

    func finishSetup() { stage = .ready }

    #if DEBUG
        /// Five nights are there from the start; only the way to them is played. Starts in the setup, or in the tabs
        /// with `-krok gotowe`.
        private func open(_ scenario: StrapRehearsal.Scenario) async {
            guard let data = try? await AppData.rehearsal() else {
                stage = .failed
                return
            }
            let isReady = SetupStep.launchName == "gotowe"
            let step = SetupStep.fromLaunch
            let source = StrapRehearsal(
                scenario, database: data.database, hasKey: isReady || step == .profile || step == .sync)
            self.data = data
            strap = StrapModel(source: source, database: data.database)
            if isReady {
                await strap?.refresh()
                Task { await strap?.sync() }
            }
            stage = isReady ? .ready : .setup
        }
    #endif
}

/// What the "Opaska" tab can ask the whole app for.
@MainActor struct AppActions {
    let showDemo: () -> Void
    let erased: () async -> Void
    var reminder: SyncReminder { StrapService.shared.reminder }
    func enableReminder() async throws -> Bool { try await StrapService.shared.enableReminder() }
}
