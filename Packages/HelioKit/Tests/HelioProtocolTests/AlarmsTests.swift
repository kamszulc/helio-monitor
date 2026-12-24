import Foundation
import HelioTestSupport
import Testing

@testable import HelioProtocol

/// The first four are a port of unstrap's `AlarmsAndSettingsTest.kt`: replies captured from a Helio Strap
/// (firmware 3.25.0.3). Without clearing all alarms, which the app never does.
@Suite struct AlarmCodecTests {
    private func list(_ hex: String) throws -> [StrapAlarm] { try AlarmCodec.alarms(in: [UInt8](hex: hex)) }

    @Test func capabilities() throws {
        let known = try AlarmCapabilities(reply: [UInt8](hex: "02030a000000"))
        #expect(known == AlarmCapabilities(version: 3, limit: 10, hasTitles: false))
        #expect(known.isKnown)
        #expect(try !AlarmCapabilities(reply: [2, 3, 10, 1]).isKnown)
        #expect(try !AlarmCapabilities(reply: [2, 4, 10, 0]).isKnown)
        #expect(try !AlarmCapabilities(reply: [2, 0, 10, 0]).isKnown)
        #expect(throws: StrapError.malformedReply(endpoint: 0x000F)) { try AlarmCapabilities(reply: [2, 3, 10]) }
    }

    @Test func readsTheList() throws {
        let alarm = try #require(try list("0a010004072d000000000100").first)
        #expect(alarm.id == 4)
        #expect((alarm.hour, alarm.minute) == (7, 45))
        #expect(alarm.ringsOnce && !alarm.isEnabled && alarm.days.isEmpty)
        #expect(try list("0a00").isEmpty)
    }

    @Test func writes() throws {
        var alarm = StrapAlarm(hour: 7, minute: 30, days: .workWeek)
        alarm.id = 1
        #expect(AlarmCodec.addRequest(alarm).hex == "03010401071e1f0000000100")
        alarm.isEnabled = false
        #expect(AlarmCodec.replaceRequest(alarm).hex == "07010001071e1f0000000100")
        #expect(AlarmCodec.deleteRequest(alarm).hex == "050101")
        #expect(throws: Never.self) { try AlarmCodec.verify([4, 1]) }
        #expect(throws: StrapError.rejected(endpoint: 0x000F, status: 2)) { try AlarmCodec.verify([4, 2]) }
        #expect(throws: StrapError.malformedReply(endpoint: 0x000F)) { try AlarmCodec.verify([4]) }
    }

    @Test func workdayCalendarStaysUntilDaysAreChosen() throws {
        var alarm = try #require(try list("0a010404072d800000000100").first)
        #expect(alarm.followsWorkdayCalendar && !alarm.ringsOnce)
        #expect(AlarmCodec.replaceRequest(alarm).hex == "07010404072d800000000100")
        alarm.days = .weekend
        #expect(AlarmCodec.replaceRequest(alarm).hex == "07010404072d600000000100")
    }

    @Test func unknownBitsAreWrittenBack() throws {
        // Every flag but "enabled", high day bits, another source and smart wake-up minutes.
        var alarm = try #require(try list("0a01fb04072d81ffff7f091e").first)
        alarm.isEnabled = true
        alarm.setTime(hour: 23, minute: 59)
        #expect(AlarmCodec.replaceRequest(alarm).hex == "0701ff04173b81ffff7f091e")
        alarm.isEnabled = false
        alarm.days = .everyDay
        #expect(AlarmCodec.replaceRequest(alarm).hex == "0701fb04173b7fffff7f091e")
    }

    @Test(arguments: [
        "", "0a", "0b00", "0a01", "0a020004072d000000000100", "0a010004072d0000000001", "0a010004072d00000000010000",
        // 24:00, 7:60, and the same number twice.
        "0a01000418000000000001 00", "0a010004073c000000000100", "0a020004072d0000000001000004082d000000000100",
    ])
    func aListThatIsNotClearIsRefused(_ hex: String) {
        #expect(throws: StrapError.malformedReply(endpoint: 0x000F)) { try list(hex) }
    }

    @Test func picksOnlyFreeNumbers() throws {
        var list = AlarmList(limit: 4)
        for minute in 0..<4 { try list.apply(.add(StrapAlarm(hour: 6, minute: minute))) }
        #expect(list.alarms.map(\.id) == [1, 2, 3, 0])
        #expect(list.isFull)
        #expect(throws: AlarmError.limitReached) { try list.apply(.add(StrapAlarm(hour: 8, minute: 0))) }
        try list.apply(.delete(list.alarms[1]))
        #expect(try list.apply(.add(StrapAlarm(hour: 8, minute: 0))).id == 2)
        #expect(AlarmList(limit: 0).isFull)
    }
}

@Suite(.timeLimit(.minutes(1))) struct AlarmSessionTests {
    private let key: AuthKey
    private let strap: SimulatedStrap
    private let clock = ManualClock()
    /// Set in Zepp under number 4: 7:45, once, off.
    private let foreign = [UInt8]([0, 4, 7, 45, 0, 0, 0, 0, 1, 0])

    init() throws {
        key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        strap = SimulatedStrap(authKey: key)
    }

    private func connected() async throws -> StrapSession {
        await strap.configure { [foreign] in $0.alarms = [4: foreign] }
        let session = StrapSession(transport: strap, authKey: key, clock: clock)
        try await session.connect()
        return session
    }

    private func sent() async -> [UInt8] { await strap.received(on: Endpoint.alarms).compactMap(\.payload.first) }

    @Test func addChangeDelete() async throws {
        let session = try await connected()
        var list = try await session.change(.add(StrapAlarm(hour: 6, minute: 30, days: .workWeek)))
        #expect(list.alarms.map(\.id) == [1, 4])
        // Read before the change and after it.
        #expect(await sent() == [1, 9, 3, 1, 9])

        var later = list.alarms[0]
        later.setTime(hour: 7, minute: 0)
        later.isEnabled = false
        list = try await session.change(.replace(list.alarms[0], with: later))
        #expect(list.alarms[0] == later)
        #expect(await strap.alarms[1] == [0, 1, 7, 0, 0x1F, 0, 0, 0, 1, 0])

        list = try await session.change(.delete(later))
        #expect(list.alarms.map(\.id) == [4])
        #expect(try await session.readAlarms() == list)
        // The alarm from Zepp was never touched.
        #expect(await strap.alarms == [4: foreign])
    }

    @Test func fillsUpToTheLimitAndNeverOverwrites() async throws {
        let session = try await connected()
        // All at once: they must not pick the same number.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for minute in 0..<9 {
                group.addTask { _ = try await session.change(.add(StrapAlarm(hour: 5, minute: minute))) }
            }
            try await group.waitForAll()
        }
        let list = try await session.readAlarms()
        #expect(list.isFull)
        #expect(Set(list.alarms.filter { $0.hour == 5 }.map(\.minute)) == Set(0..<9))
        #expect(await strap.alarms[4] == foreign)
        let before = await sent().count(where: { $0 == 3 })
        await #expect(throws: AlarmError.limitReached) {
            try await session.change(.add(StrapAlarm(hour: 9, minute: 0)))
        }
        #expect(await sent().count(where: { $0 == 3 }) == before)
    }

    @Test func refusalAndEmptyPromise() async throws {
        let session = try await connected()
        await strap.inject(.reply([[4, 0]]), at: .addAlarm)
        await #expect(throws: StrapError.rejected(endpoint: 0x000F, status: 0)) {
            try await session.change(.add(StrapAlarm(hour: 9, minute: 0)))
        }
        // Says yes and does nothing.
        await strap.inject(.reply([[4, 1]]), at: .addAlarm)
        await #expect(throws: AlarmError.notSaved) {
            try await session.change(.add(StrapAlarm(hour: 9, minute: 0)))
        }
        #expect(try await session.readAlarms().alarms.count == 1)
    }

    @Test func linkBreaksDuringAChange() async throws {
        let session = try await connected()
        await strap.inject(.disconnect, at: .addAlarm)
        await #expect(throws: StrapError.connectionLost) {
            try await session.change(.add(StrapAlarm(hour: 9, minute: 0)))
        }
        await #expect(throws: StrapError.connectionLost) { try await session.readAlarms() }
    }

    @Test func silenceEndsInATimeoutAndTheNextReadingWorks() async throws {
        let session = try await connected()
        await strap.inject(.silence, at: .addAlarm)
        let change = Task { try await session.change(.add(StrapAlarm(hour: 9, minute: 0))) }
        #expect(await eventually { await sent().last == 3 })
        #expect(await eventually { clock.isSleeping(for: .seconds(10)) })
        clock.advance(by: .seconds(10))
        await #expect(throws: StrapError.timeout(.request(endpoint: 0x000F))) { try await change.value }
        #expect(try await session.readAlarms().alarms.count == 1)
    }

    @Test func oneTimeAlarmSwitchesItselfOff() async throws {
        let session = try await connected()
        let seen = try await session.change(.add(StrapAlarm(hour: 6, minute: 0))).alarms[0]
        let changes = await session.alarmChanges()
        try await strap.ring(seen.id)
        var iterator = changes.makeAsyncIterator()
        #expect(try await iterator.next() != nil)
        #expect(try await !session.readAlarms().alarms[0].isEnabled)

        // The screen still showed it as on: nothing is written over the new state.
        var edited = seen
        edited.setTime(hour: 6, minute: 5)
        await #expect(throws: AlarmError.changedOnStrap) { try await session.change(.replace(seen, with: edited)) }
        await #expect(throws: AlarmError.changedOnStrap) { try await session.change(.delete(seen)) }
        #expect(await sent().allSatisfy { ![5, 7].contains($0) })
        await strap.dropConnection()
        await #expect(throws: (any Error).self) {
            while try await iterator.next() != nil {}
            throw CancellationError()
        }
    }

    @Test func aStrapWithoutKnownAlarmsIsNotWrittenTo() async throws {
        await strap.configure { $0.alarmVersion = [2, 4, 10, 0] }
        let session = try await connected()
        await #expect(throws: AlarmError.unknownFormat) {
            try await session.change(.add(StrapAlarm(hour: 9, minute: 0)))
        }
        #expect(await sent() == [1])

        let bare = SimulatedStrap(authKey: key, services: SimulatedStrap.defaultServices.filter { $0.key != 0x000F })
        let other = StrapSession(transport: bare, authKey: key)
        try await other.connect()
        await #expect(throws: StrapError.endpointUnavailable(0x000F)) { try await other.readAlarms() }
    }
}
