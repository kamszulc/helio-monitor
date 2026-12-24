import HelioDemo
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor

/// Lays out whole screens with the environment they get in the app; one that misses something crashes here.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ScreenTests {
    private func show(_ view: some View, size: DynamicTypeSize) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView: view.dynamicTypeSize(size))
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!controller.view.subviews.isEmpty)
        window.isHidden = true
    }

    private var actions: AppActions { AppActions(showDemo: {}, erased: {}) }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func screensOnSampleAndRealData(_ size: DynamicTypeSize) async throws {
        let sample = try await AppData.demo(DemoData(.fiveNights, now: DemoLaunch.now()))
        let sampleStrap = try #require(await StrapModel.demo(sample))
        let real = try await AppData.rehearsal()
        let realStrap = StrapModel(
            source: StrapRehearsal(.accepted, database: real.database, hasKey: true), database: real.database)

        try await show(
            MainTabs().environment(\.appData, sample).environment(sampleStrap), size: size)
        try await show(
            MainTabs(actions: actions).environment(\.appData, real).environment(realStrap), size: size)
        try await show(
            StrapScreen(actions: actions).environment(\.appData, real).environment(realStrap), size: size)
        try await show(
            SetupFlow(showDemo: {}, finish: {}).environment(\.appData, real).environment(realStrap), size: size)
        for screen in [
            AnyView(ProfileScreen()), AnyView(ReplaceKeyScreen()), AnyView(ConnectionLogScreen()),
            AnyView(AboutScreen()), AnyView(PlacesScreen()), AnyView(LicenseScreen(license: .grdb)),
        ] {
            try await show(
                NavigationStack { screen }.environment(\.appData, real).environment(realStrap), size: size)
        }
    }

    @Test func theDemoStrapSyncs() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        let before = try #require(strap.lastSync)
        await strap.sync()
        for _ in 0..<1_000 where strap.lastSync == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try #require(strap.lastSync) > before)
        #expect(strap.problem == nil)

        let away = try await AppData.demo(DemoData(.staleSync, now: DemoLaunch.now()))
        #expect(try #require(await StrapModel.demo(away)).problem == .link(.notFound))
    }
}
