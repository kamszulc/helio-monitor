import Foundation
import HelioDemo
import HelioProtocol
import HelioStore
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor

/// The "Alarmy" screen without a strap.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AlarmTests {
    private let database: HelioDatabase
    private let key: AuthKey
    private let defaults: UserDefaults

    init() throws {
        database = try HelioDatabase()
        key = try AuthKey(bytes: (0..<16).map { $0 * 3 })
        defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
    }

    private func connected(_ scenario: StrapRehearsal.Scenario) async throws -> StrapModel {
        let source = StrapRehearsal(scenario, database: database, pause: .milliseconds(5))
        let strap = StrapModel(source: source, database: database, readings: ReadingStore(defaults: defaults))
        await strap.setKey(key)
        for _ in 0..<2_000 where !strap.isConnected { try await Task.sleep(for: .milliseconds(5)) }
        #expect(strap.isConnected)
        return strap
    }

    @Test func changesAreShownAsTheStrapHasThem() async throws {
        let strap = try await connected(.accepted)
        let alarms = strap.alarms
        #expect(alarms.known == nil)
        await alarms.follow()
        let first = try #require(alarms.known?.list.alarms.first)

        #expect(await alarms.apply(.add(StrapAlarm(hour: 5, minute: 15))))
        #expect(alarms.known?.list.alarms.count == 4)
        var off = first
        off.isEnabled = false
        #expect(await alarms.apply(.replace(first, with: off)))
        #expect(alarms.known?.list.alarms.first == off)
        #expect(await alarms.apply(.delete(off)))
        #expect(alarms.known?.list.alarms.contains { $0.id == off.id } == false)

        // Changed elsewhere since the user saw it.
        #expect(await !alarms.apply(.delete(first)))
        #expect(alarms.problem == .changedOnStrap)
        #expect(alarms.known?.list.alarms.count == 3)
        await alarms.refresh()
        #expect(alarms.problem == nil)
    }

    @Test func theLimitIsTheStrapsOwn() async throws {
        let alarms = try await connected(.accepted).alarms
        await alarms.follow()
        for minute in 0..<7 { #expect(await alarms.apply(.add(StrapAlarm(hour: 5, minute: minute)))) }
        #expect(alarms.known?.list.isFull == true)
        #expect(await !alarms.apply(.add(StrapAlarm(hour: 9, minute: 0))))
        #expect(alarms.problem == .full)
        #expect(alarms.known?.list.alarms.count == 10)
    }

    @Test func aRefusalChangesNothing() async throws {
        let alarms = try await connected(.noAlarms).alarms
        await alarms.follow()
        let before = alarms.known?.list
        #expect(await !alarms.apply(.add(StrapAlarm(hour: 5, minute: 15))))
        #expect(alarms.problem == .refused)
        #expect(alarms.known?.list == before)
        #expect(alarms.saving == nil)
    }

    @Test func aBrokenLinkKeepsTheLastKnownListAndItsDate() async throws {
        let strap = try await connected(.alarmInterrupted)
        await strap.alarms.follow()
        let before = try #require(strap.alarms.known)
        #expect(await !strap.alarms.apply(.add(StrapAlarm(hour: 5, minute: 15))))
        #expect(strap.alarms.problem == .unsure)
        #expect(strap.alarms.known == before)

        // The next launch, before the strap is there.
        let next = StrapModel(
            source: StrapRehearsal(.notFound, database: database, hasKey: true), database: database,
            readings: ReadingStore(defaults: defaults))
        #expect(next.alarms.known == before)
        #expect(await !next.alarms.apply(.delete(before.list.alarms[0])))
        #expect(next.alarms.known == before)
        try await next.erase(includingKey: false)
        #expect(next.alarms.known == nil)
        #expect(AlarmStore(defaults: defaults).load() == nil)
    }

    @Test(.language(.polish)) func words() {
        #expect(AlarmText.time(StrapAlarm(hour: 6, minute: 5)) == "6:05")
        #expect(AlarmText.days(StrapAlarm(hour: 6, minute: 5)) == "Jednorazowo")
        #expect(AlarmText.days(StrapAlarm(hour: 6, minute: 5, days: .workWeek)) == "Od poniedziałku do piątku")
        let some = StrapAlarm(hour: 6, minute: 5, days: [.day(0), .day(2), .day(6)])
        #expect(AlarmText.days(some) == "Pn, Śr, Nd")
        #expect(AlarmText.spoken(some) == "6:05, poniedziałek, środa, niedziela")
        #expect(AlarmProblem(StrapError.timeout(.request(endpoint: 0x000F)), isSaving: true) == .unsure)
        #expect(AlarmProblem(StrapError.connectionLost, isSaving: false) == .notRead)
        #expect(AlarmProblem(StrapError.endpointUnavailable(0x000F), isSaving: false) == .unsupported)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func screens(_ size: DynamicTypeSize) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for scenario in [DemoScenario.goodNight, .staleSync] {
            let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
            let strap = try #require(await StrapModel.demo(data))
            let alarm = try #require(strap.alarms.known?.list.alarms.first)
            for screen in [
                AnyView(NavigationStack { AlarmsScreen() }), AnyView(AlarmEditor(subject: .new)),
                AnyView(AlarmEditor(subject: .existing(alarm))),
            ] {
                let window = UIWindow(windowScene: scene)
                let controller = UIHostingController(
                    rootView: screen.environment(\.appData, data).environment(strap).dynamicTypeSize(size))
                window.rootViewController = controller
                window.isHidden = false
                controller.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                #expect(!controller.view.subviews.isEmpty)
                window.isHidden = true
            }
        }
    }
}
