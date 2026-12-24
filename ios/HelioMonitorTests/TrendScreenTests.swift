import HelioAnalytics
import HelioDemo
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor

/// Lays out the trend screens in every state on a small and a large phone, and measures the parts with numbers.
@MainActor @Suite(.serialized, .timeLimit(.minutes(3))) struct TrendScreenTests {
    nonisolated static let phones = [CGSize(width: 375, height: 667), CGSize(width: 440, height: 956)]
    nonisolated static let texts = [DynamicTypeSize.large, .accessibility5]

    /// Height the content wants at the width of `phone`, or nil when it would stick out of it.
    private func height(_ view: some View, on phone: CGSize, text: DynamicTypeSize) -> CGFloat? {
        let width = phone.width - 2 * DS.Spacing.screen
        let controller = UIHostingController(rootView: view.dynamicTypeSize(text))
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return size.width <= width + 0.5 ? size.height : nil
    }

    private func show(_ view: some View, on phone: CGSize, text: DynamicTypeSize) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: phone)
        let controller = UIHostingController(rootView: view.dynamicTypeSize(text))
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        controller.view.layoutIfNeeded()
        #expect(!controller.view.subviews.isEmpty)
        window.isHidden = true
    }

    /// Or `readingsFit` would prove nothing.
    @Test func contentThatSticksOutIsFound() {
        let wide = Text(verbatim: "too wide").frame(width: 500)
        let phone = Self.phones[0]
        #expect(height(wide, on: phone, text: .large) == nil)
        #expect(height(HStack { wide }.frame(maxWidth: .infinity, alignment: .leading), on: phone, text: .large) == nil)
        #expect(height(Text(verbatim: "fits"), on: phone, text: .large) != nil)
    }

    /// Screens lay out with the environment they get in the app; one that misses something crashes here.
    @Test(arguments: phones, texts) func everyScreen(_ phone: CGSize, _ text: DynamicTypeSize) async throws {
        for scenario in [DemoScenario.missingData, .firstDay, .staleSync] {
            let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
            let strap = try #require(await StrapModel.demo(data))
            let history = try await TrendHistory.load(from: data.database, now: data.now)
            func inApp(_ view: some View) -> some View {
                NavigationStack { view }.environment(\.appData, data).environment(strap)
            }
            try await show(
                TrendsScreen().environment(\.appData, data).environment(strap), on: phone, text: text)
            for kind in [TrendKind.sleep, .steps, .form] {
                for unit in CalendarPeriod.Unit.allCases {
                    let detail = TrendDetail(
                        series: history.series(kind),
                        period: .constant(CalendarPeriod(unit, containing: history.today)), today: history.today,
                        earliest: history.earliest)
                    try await show(inApp(detail), on: phone, text: text)
                }
                let day = DayMeasurementsScreen(series: history.series(kind), today: history.today, day: history.today)
                try await show(inApp(day), on: phone, text: text)
            }
            let workouts = try await WorkoutHistory.load(from: data)
            for unit in CalendarPeriod.Unit.allCases {
                let screen = WorkoutTrendScreen(
                    entries: workouts.entries, period: .constant(CalendarPeriod(unit, containing: history.today)),
                    today: history.today, earliest: history.earliest)
                try await show(inApp(screen), on: phone, text: text)
            }
            let export = ExportScreen(ExportRequest(kinds: [.hrv], span: .week))
            try await show(
                export.environment(\.appData, data).environment(strap), on: phone, text: text)
        }
    }

    @Test(arguments: phones, texts) func readingsFit(_ phone: CGSize, _ text: DynamicTypeSize) async throws {
        let data = try await AppData.demo(DemoData(.missingData, now: DemoLaunch.now()))
        let history = try await TrendHistory.load(from: data.database, now: data.now)
        let today = history.today
        for kind in TrendKind.allCases {
            let series = history.series(kind)
            for unit in CalendarPeriod.Unit.allCases {
                let period = CalendarPeriod(unit, containing: today)
                for chosen in [nil, series.points(in: period).last?.day] {
                    let reading = TrendReading(series: series, period: period, today: today, chosen: chosen)
                    #expect(height(reading, on: phone, text: text) != nil, "\(kind) \(text)")
                }
                let card = TrendCard(series: series, period: period, today: today)
                #expect(height(card, on: phone, text: text) != nil, "\(kind) \(text)")
            }
            #expect(height(TrendLabel(kind: kind), on: phone, text: text) != nil, "\(kind) \(text)")
        }
    }

    /// The axis keeps the norm and every value in view, and totals start at 0.
    @Test func theScaleHoldsEverything() async throws {
        let data = try await AppData.demo(DemoData(.weakNight, now: DemoLaunch.now()))
        let history = try await TrendHistory.load(from: data.database, now: data.now)
        for kind in TrendKind.allCases {
            let series = history.series(kind)
            let period = CalendarPeriod(.year, containing: history.today)
            let plot = TrendPlot(series: series, period: period, today: history.today, chosen: .constant(nil))
            let scale = plot.scale
            #expect(series.points(in: period).compactMap(\.value).allSatisfy(scale.contains), "\(kind)")
            if let norm = series.norm { #expect(scale.contains(norm.lowerBound) && scale.contains(norm.upperBound)) }
            if kind.isTotal { #expect(scale.lowerBound == 0) }
        }
    }

    /// The longest chart. Generous, because it is a debug build on a busy Mac; a real frame has to be watched on the
    /// phone.
    @Test func aYearRedrawsQuickly() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let history = try await TrendHistory.load(from: data.database, now: data.now, shownDays: nil)
        let series = history.series(.hrv)
        let period = CalendarPeriod(.year, containing: history.today)
        func chart(_ chosen: DayNumber?) -> AnyView {
            AnyView(TrendPlot(series: series, period: period, today: history.today, chosen: .constant(chosen)))
        }
        let controller = UIHostingController(rootView: chart(nil))
        controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 400)
        controller.view.layoutIfNeeded()
        let points = series.points(in: period).suffix(20)
        let time = ContinuousClock().measure {
            for point in points {
                controller.rootView = chart(point.day)
                controller.view.layoutIfNeeded()
            }
        }
        print("one redraw of the year chart: \(time / points.count)")
        #expect(time / points.count < .milliseconds(200))
    }
}
