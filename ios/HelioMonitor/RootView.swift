import HelioDemo
import HelioLanguage
import SwiftUI
import UIKit

struct RootView: View {
    @State private var demo = DemoLaunch.scenario()
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if let demo {
            DemoMode(scenario: demo, close: { self.demo = nil }, content: { MainTabs() })
        } else {
            real
                .task { await app.open() }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    Task {
                        if app.stage == .failed { await app.retry() } else { await app.strap?.refresh() }
                    }
                }
                // A phone that locks itself in the middle of the first sync would only slow it down.
                .onChange(of: app.strap?.isSyncing ?? false) { _, isSyncing in
                    UIApplication.shared.isIdleTimerDisabled = isSyncing
                }
        }
    }

    @ViewBuilder private var real: some View {
        if let data = app.data, let strap = app.strap, app.stage == .setup || app.stage == .ready {
            Group {
                if app.stage == .setup {
                    SetupFlow(showDemo: showDemo, finish: app.finishSetup)
                } else {
                    MainTabs(actions: AppActions(showDemo: showDemo, erased: app.updateStage))
                }
            }
            .environment(\.appData, data)
            .environment(strap)
        } else if app.stage == .failed {
            ScrollView {
                EmptyState(
                    title: localized(.Common.openFailedTitle),
                    message: localized(.Common.openFailedMessage),
                    symbol: "exclamationmark.triangle", actionTitle: localized(.Common.actionRetry),
                    action: { Task { await app.retry() } }
                )
                .padding(DS.Spacing.screen)
            }
            .background(DS.Palette.background)
        } else {
            DS.Palette.background.color.ignoresSafeArea()
        }
    }

    private func showDemo() { demo = .goodNight }
}
