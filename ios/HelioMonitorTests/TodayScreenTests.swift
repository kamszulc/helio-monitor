import Foundation
import HelioBLE
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import Observation
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor

/// Lays "Dziś" out on a small and a large phone in every scenario, and checks when the strap is asked to measure.
@MainActor @Suite(.serialized, .timeLimit(.minutes(5))) struct TodayScreenTests {
    private static let phones = [CGSize(width: 375, height: 667), CGSize(width: 440, height: 956)]
    private static let sizes = [DynamicTypeSize.large, .xxLarge, .accessibility5]

    private func show(_ view: some View, phone: CGSize) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view.environment(\.scenePhase, .active))
        window.isHidden = false
        window.frame = CGRect(origin: .zero, size: phone)
        window.layoutIfNeeded()
        return window
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews)
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    /// The tallest vertical scroll view: the page itself.
    private func page(_ window: UIWindow) -> UIScrollView? {
        scrollViews(in: window).max { $0.contentSize.height < $1.contentSize.height }
    }

    private func expectToFit(_ view: some View, phone: CGSize, _ name: String) async throws {
        let window = try show(view, phone: phone)
        defer { window.isHidden = true }
        await until { (page(window)?.contentSize.height ?? 0) > 200 }
        try await Task.sleep(for: .milliseconds(50))
        let page = try #require(page(window))
        #expect(page.contentSize.width <= phone.width + 0.5, "\(name), \(phone)")
    }

    /// Makes sure that the check above can fail.
    @Test func aWidePageIsNoticed() async throws {
        let window = try show(
            ScrollView { Color.clear.frame(width: 600, height: 900) }, phone: Self.phones[0])
        defer { window.isHidden = true }
        await until { (page(window)?.contentSize.height ?? 0) > 200 }
        #expect(try #require(page(window)).contentSize.width > Self.phones[0].width)
    }

    @Test(arguments: DemoScenario.recentCases)
    func everyScenarioFits(_ scenario: DemoScenario) async throws {
        let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        let today = try await TodayDay.load(from: data.database, now: data.now)
        let paths: [[TodayScreen.Destination]] =
            [[], [.recovery], [.measure(.sleep)], [.measure(.steps)]] + Indicator.allCases.map { [.indicator($0)] }
        for phone in Self.phones {
            for size in Self.sizes {
                for path in paths {
                    try await expectToFit(
                        TodayScreen(path: path, openWorkout: {})
                            .environment(\.appData, data).environment(strap).dynamicTypeSize(size),
                        phone: phone, "\(scenario) \(size) \(path)")
                }
                if let yesterday = today.neighbour(-1), today.hasEarlier {
                    try await expectToFit(
                        TodayScreen(day: yesterday, openWorkout: {})
                            .environment(\.appData, data).environment(strap).dynamicTypeSize(size),
                        phone: phone, "\(scenario) \(size) yesterday")
                }
            }
        }
    }

    /// The name of the card and the whole number have to fit under the title.
    @Test func recoveryIsSeenWithoutScrolling() async throws {
        let data = try await AppData.demo(DemoData(.weakNight, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        for phone in Self.phones {
            for size in Self.sizes {
                let window = try show(
                    MainTabs().environment(\.appData, data).environment(strap).dynamicTypeSize(size), phone: phone)
                defer { window.isHidden = true }
                await until { (page(window)?.contentSize.height ?? 0) > 200 }
                let insets = try #require(page(window)).adjustedContentInset
                let number = UIHostingController(
                    rootView: Text(verbatim: "100").font(
                        DS.Typography.display(DS.Size.heroNumberMax, limit: DS.Size.heroNumberMax)))
                let height = number.sizeThatFits(in: phone).height + DS.Size.symbol + 2 * DS.Spacing.l
                #expect(insets.top + height <= phone.height - insets.bottom, "\(phone) \(size)")
            }
        }
    }

    // MARK: - Live heart rate

    @Test func measuresOnlyWhileTheScreenIsVisible() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let source = LiveSource()
        let strap = StrapModel(source: source, database: data.database)
        let stage = Stage()
        let window = try show(
            StageView(stage: stage).environment(\.appData, data).environment(strap), phone: Self.phones[1])
        defer { window.isHidden = true }

        await until { source.running == 1 }
        stage.isOnToday = false
        await until { source.running == 0 }
        stage.isOnToday = true
        await until { source.running == 1 }
        stage.phase = .background
        await until { source.running == 0 }
        stage.phase = .active
        await until { source.running == 1 }
        source.isConnected = false
        await until { source.running == 0 }
        #expect(source.mostAtOnce == 1)
    }

    @Test func detailsAndEarlierDaysDoNotMeasure() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let yesterday = try await TodayDay.load(from: data.database, now: data.now).neighbour(-1)
        for screen in [
            TodayScreen(path: [.recovery], openWorkout: {}), TodayScreen(day: yesterday, openWorkout: {}),
        ] {
            let source = LiveSource()
            let strap = StrapModel(source: source, database: data.database)
            let window = try show(
                screen.environment(\.appData, data).environment(strap), phone: Self.phones[1])
            await until { (page(window)?.contentSize.height ?? 0) > 200 }
            try await Task.sleep(for: .milliseconds(200))
            #expect(source.started == 0)
            window.isHidden = true
        }
    }

    @Test(.language(.polish)) func liveReadingNeverShowsAnOldNumber() async throws {
        let source = LiveSource()
        let strap = StrapModel(source: source, database: try HelioDatabase())
        let live = LiveHeartRate(freshness: .milliseconds(200), retryPause: .milliseconds(20))
        let start = Date(timeIntervalSince1970: 1_796_892_060)
        let task = Task { await live.follow(strap) }
        await until { source.running == 1 }
        #expect(live.status == .waiting)
        #expect(live.beatsPerMinute == nil)

        source.send(61, at: start)
        await until { live.beatsPerMinute == 61 }
        source.send(64, at: start + 1)
        await until { live.beatsPerMinute == 64 }
        #expect(live.note == "Ostatnie 2 minuty: 61–64")
        source.send(nil, at: start + 2)
        await until { live.status == .noPulse }
        #expect(live.beatsPerMinute == nil)
        #expect(live.trace.map(\.value) == [61, 64, nil])
        source.send(70, at: start + 121)
        await until { live.beatsPerMinute == 70 }
        #expect(live.trace.map(\.value) == [nil, 70])

        // The strap goes silent without ending the stream.
        await until { live.beatsPerMinute == nil }
        #expect(live.status == .noPulse)

        // The stream breaks, and is started again.
        source.fail()
        await until { source.started == 2 && source.running == 1 }
        #expect(live.trace.isEmpty)

        task.cancel()
        await task.value
        await until { source.running == 0 }
        #expect(live.beatsPerMinute == nil)
    }

    @Test(.language(.polish)) func aSilentStrapIsSaidPlainlyAndRecoversByItself() async throws {
        let source = LiveSource()
        let strap = StrapModel(source: source, database: try HelioDatabase())
        let live = LiveHeartRate(retryPause: .milliseconds(20), silence: .milliseconds(300))
        let task = Task { await live.follow(strap) }
        await until { source.running == 1 }
        #expect(live.status == .waiting)

        // On the charger: the request is accepted, nothing comes, also after asking again.
        await until { live.status == .silent }
        #expect(live.note == "Brak odczytu. Sprawdź, czy opaska jest na nadgarstku.")
        #expect(live.beatsPerMinute == nil && live.trace.isEmpty)
        await until { source.started >= 3 }
        #expect(live.status == .silent)
        #expect(source.mostAtOnce == 1)

        await until {
            source.send(61, at: .now)
            return live.beatsPerMinute == 61
        }
        #expect(live.status == .measuring)
        // Put on the charger again.
        await until { live.status == .silent }
        #expect(live.beatsPerMinute == nil)

        task.cancel()
        await task.value
        await until { source.running == 0 }
        #expect(live.status == .waiting)
    }

    @Test func pullingDownWaitsForTheEndOfTheSync() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        await strap.syncToEnd()
        #expect(!strap.isSyncing)
        #expect(!strap.isWaitingToSync)

        let away = try await AppData.demo(DemoData(.staleSync, now: DemoLaunch.now()))
        let far = StrapModel(
            source: DemoStrap(away, demo: try #require(away.demo)), database: away.database,
            patience: .milliseconds(50))
        await far.syncToEnd()
        #expect(far.problem == .link(.notFound))
    }
}

@MainActor @Observable private final class Stage {
    var isOnToday = true
    var phase = ScenePhase.active
}

/// The tab bar with a neighbour to switch to.
private struct StageView: View {
    @Bindable var stage: Stage

    var body: some View {
        TabView(selection: $stage.isOnToday) {
            Tab("Dziś", systemImage: "calendar", value: true) { TodayScreen(openWorkout: {}) }
            Tab("Inna", systemImage: "heart", value: false) { Text(verbatim: "Inna") }
        }
        .environment(\.scenePhase, stage.phase)
    }
}

/// A connected strap that counts how many live measurements run.
@MainActor @Observable private final class LiveSource: StrapSource {
    let state = StrapService.State.running
    var isConnected = true
    var bluetooth: BluetoothStatus { isConnected ? .connected : .searching }
    let isSyncing = false
    let progress: SyncProgress? = nil
    let lastReport: SyncReport? = nil
    let finishedSyncs = 0
    let failure: (any Error)? = nil
    let log = ConnectionLog()
    private(set) var running = 0
    private(set) var started = 0
    private(set) var mostAtOnce = 0
    @ObservationIgnored private var output: AsyncThrowingStream<HeartRateSample, any Error>.Continuation?

    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? {
        guard isConnected else { return nil }
        let (stream, output) = AsyncThrowingStream<HeartRateSample, any Error>.makeStream()
        self.output = output
        started += 1
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        output.onTermination = { [weak self] _ in Task { @MainActor in self?.running -= 1 } }
        return stream
    }

    func send(_ bpm: Int?, at date: Date) { output?.yield(HeartRateSample(date: date, bpm: bpm)) }
    func fail() { output?.finish(throwing: StrapError.notConnected) }

    func readStrap() async -> StrapReading? { nil }
    func setKey(_ key: AuthKey) async throws {}
    func removeKey() async throws {}
    func syncNow() async {}
    func stop() async {}
}
