import SwiftUI

@main
struct HelioMonitorApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() { ExportFiles.removeAll() }

    var body: some Scene {
        WindowGroup {
            // Unit tests run inside the app; it must not open the real data under them.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                RootView()
                    .environment(StrapService.shared)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            // After a problem the user could fix in Settings.
            case .active:
                StrapService.shared.start()
                Task { await PlacesModel.shared.start() }
            case .background: StrapService.shared.scheduleRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(StrapService.refreshTaskID)) {
            await StrapService.shared.refresh()
        }
    }
}
