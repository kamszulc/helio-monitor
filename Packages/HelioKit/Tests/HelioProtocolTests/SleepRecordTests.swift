import Foundation
import HelioTestSupport
import Testing

@testable import HelioProtocol

@Suite struct SleepRecordTests {
    private static let warsaw = TimeZone(identifier: "Europe/Warsaw")!

    private func epoch(_ text: String) throws -> Int { Int(try Date(text, strategy: .iso8601).timeIntervalSince1970) }

    private func parse(_ fixtures: SleepFixture..., zone: TimeZone = warsaw) -> ParsedHistory {
        parse(fixtures.flatMap(\.bytes), at: fixtures[0].time, zone: zone)
    }

    private func parse(_ payload: [UInt8], at time: Int, zone: TimeZone = warsaw) -> ParsedHistory {
        HealthParser.parse(
            HistoryChunk(
                type: .sleep, firstRecordTime: HistoryTime(epochSeconds: time, timeZone: zone), payload: payload),
            timeZone: zone, now: Date(timeIntervalSince1970: TimeInterval(time + 86_400 * 3)))
    }

    private func records(_ parsed: ParsedHistory) -> [SleepRecord] {
        if case .sleep(let records) = parsed.records { records } else { [] }
    }

    /// Midnight that starts 2026-10-16 in Warsaw (UTC+2).
    private func midnight() throws -> Int { try epoch("2026-10-15T22:00:00Z") }

    @Test func nightOverMidnight() throws {
        let midnight = try midnight()
        var fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight)
        fixture.stages = [(1410, 1439, 7), (1440, 1440, 4), (1441, 1600, 5), (1601, 1700, 8), (1701, 1859, 9)]
        let parsed = parse(fixture)
        #expect(fixture.bytes.count == 594)
        #expect(parsed.nextCursor == fixture.time + 1)
        #expect(!parsed.isIncomplete)
        let record = try #require(records(parsed).first)
        #expect(record.day == CalendarDay(year: 2026, month: 10, day: 16))
        #expect(record.day.description == "2026-10-16")
        #expect(record.belongTime == midnight)
        #expect(record.naps.isEmpty)
        let main = try #require(record.mainSleep)
        #expect(main.start == midnight - 30 * 60)
        #expect(main.end == midnight + 7 * 3600)
        #expect(main.onBed == midnight - 40 * 60)
        #expect(main.offBed == midnight + 7 * 3600 + 600)
        // The last minute belongs to the stage, so a stage of one minute lasts a minute. Code 9 is an unused slot.
        #expect(main.stages.map(\.kind) == [.awake, .light, .deep, .rem])
        #expect(main.stages[0] == SleepStage(kind: .awake, start: midnight - 1800, end: midnight))
        #expect(main.stages[1] == SleepStage(kind: .light, start: midnight, end: midnight + 60))
        #expect(main.stages[2].start == main.stages[1].end)
        #expect(main.averageHeartRate == 58)
        #expect(main.score == 84)
        #expect(main.remMinutes == 90)
        #expect(main.lightMinutes == 200)
        #expect(main.deepMinutes == 80)
        #expect(main.awakeMinutes == 30)
    }

    /// Minutes count real time from the midnight the day starts with, also when the clock changes that night.
    @Test(arguments: [
        // Clocks go forward at 02:00 on 2026-03-29, back at 03:00 on 2026-10-25.
        ("2026-03-28T23:00:00Z", 6, "2026-03-29T05:00:00Z", "2026-03-29"),
        ("2026-10-24T22:00:00Z", 8, "2026-10-25T06:00:00Z", "2026-10-25"),
    ]) func nightWithClockChange(midnight: String, hours: Int, end: String, day: String) throws {
        let midnight = try epoch(midnight)
        var fixture = SleepFixture(time: midnight + 10 * 3600, belongTime: midnight)
        let stop = 1440 + hours * 60
        fixture.main = (1410, stop)
        fixture.stages = [(1410, stop - 1, 4)]
        let record = try #require(records(parse(fixture)).first)
        let main = try #require(record.mainSleep)
        #expect(record.day.description == day)
        #expect(main.start == midnight - 30 * 60)
        #expect(main.end == (try epoch(end)))
        #expect(main.stages.first?.end == main.end)
    }

    /// The strap may take midnight with the offset from before or after the change: an hour off either way.
    @Test(arguments: [-3600, 0, 3600]) func belongTimeOffByAnHour(shift: Int) throws {
        let midnight = try midnight()
        let fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight + shift)
        let record = try #require(records(parse(fixture)).first)
        #expect(record.day.description == "2026-10-16")
        #expect(record.mainSleep?.end == midnight + 7 * 3600)
    }

    @Test func versionZeroEndsAMinuteEarly() throws {
        let midnight = try midnight()
        var fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight, version: 0)
        fixture.main = (1410, 1859)
        #expect(records(parse(fixture)).first?.mainSleep?.end == midnight + 7 * 3600)
    }

    @Test func naps() throws {
        let midnight = try midnight()
        var fixture = SleepFixture(time: midnight + 20 * 3600, belongTime: midnight)
        // Two naps, unused slots between them, and one that is part of the night.
        fixture.naps = [(2280, 2309, 4), (2310, 2319, 5), (0, 0, 0), (2400, 2419, 4), (1500, 1529, 4)]
        let record = try #require(records(parse(fixture)).first)
        #expect(record.naps.count == 2)
        #expect(record.naps[0].start == midnight + 14 * 3600)
        #expect(record.naps[0].end == midnight + 14 * 3600 + 40 * 60)
        #expect(record.naps[0].stages.map(\.kind) == [.light, .deep])
        #expect(record.naps[1].end - record.naps[1].start == 20 * 60)
    }

    @Test func newestRecordOfADayWinsAndWithdrawsNaps() throws {
        let midnight = try midnight()
        var first = SleepFixture(time: midnight + 7 * 3600, belongTime: midnight)
        first.main = (1410, 1700)
        first.naps = [(1800, 1859, 4)]
        var second = SleepFixture(time: midnight + 9 * 3600, belongTime: midnight)
        // Left over from the first record.
        second.naps = first.naps
        second.hasNaps = 0
        second.main = (1410, 1790)
        var other = SleepFixture(time: midnight - 80_000, belongTime: midnight - 86_400)
        other.hasMain = 0

        #expect(records(parse(first)).first?.naps.count == 1)
        for parsed in [parse(first, second, other), parse(second, first, other)] {
            let days = records(parsed)
            #expect(days.map(\.day.description) == ["2026-10-15", "2026-10-16"])
            #expect(days.last?.time == second.time)
            #expect(days.last?.mainSleep?.end == midnight + (1790 - 1440) * 60)
            #expect(days.last?.naps.isEmpty == true)
            #expect(parsed.nextCursor == second.time + 1)
        }
        // Equally new: the later one in the list.
        second.time = first.time
        #expect(records(parse(first, second)).first?.naps.isEmpty == true)
    }

    @Test func emptyDayIsARecordWithoutSleep() throws {
        let midnight = try midnight()
        var fixture = SleepFixture(time: midnight, belongTime: midnight, hasMain: 0)
        fixture.main = (0, 0xFFFF)
        fixture.stages = []
        let record = try #require(records(parse(fixture)).first)
        #expect(record.mainSleep == nil)
        #expect(record.naps.isEmpty)
    }

    @Test func invalidValuesAreNoData() throws {
        let midnight = try midnight()
        var fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight)
        fixture.bed = (-1, 0x7FFF)
        fixture.stages = [(1500, 1400, 4), (-1, -1, 5), (1410, 1420, 8)]
        fixture.averageHeartRate = 0
        fixture.score = 0
        fixture.supportsREM = 0
        fixture.lengths = [0, -1, 1441, 0]
        let main = try #require(records(parse(fixture)).first?.mainSleep)
        #expect(main.onBed == nil)
        #expect(main.offBed == nil)
        #expect(main.stages.count == 1)
        #expect(main.averageHeartRate == nil)
        #expect(main.score == nil)
        #expect(main.remMinutes == nil)
        #expect(main.lightMinutes == nil)
        #expect(main.deepMinutes == nil)
        // A real zero stays: nothing says it is missing.
        #expect(main.awakeMinutes == 0)
    }

    @Test(arguments: [UInt8(200), 0x7F]) func stageCountIsClamped(count: UInt8) throws {
        let midnight = try midnight()
        var fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight)
        fixture.stageCount = count
        // Read as signed: 200 is negative, so none.
        #expect(records(parse(fixture)).first?.mainSleep?.stages.count == (count == 200 ? 0 : 2))
    }

    /// A damaged record must not replace a good one of the same day.
    @Test func contradictoryRecordsAreSkipped() throws {
        let midnight = try midnight()
        let good = SleepFixture(time: midnight + 7 * 3600, belongTime: midnight)
        var backwards = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight)
        backwards.main = (1860, 1410)
        let flag = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight, hasMain: 7)
        let day = SleepFixture(time: midnight + 8 * 3600, belongTime: 0)
        for bad in [backwards, flag, day] {
            let parsed = parse(good, bad)
            #expect(records(parsed).first?.time == good.time)
            #expect(parsed.skippedRecords == 1)
            #expect(parsed.isIncomplete)
            #expect(parsed.nextCursor == bad.time + 1)
        }
    }

    @Test func partOfASecondRecordIsDropped() throws {
        let midnight = try midnight()
        let fixture = SleepFixture(time: midnight + 8 * 3600, belongTime: midnight)
        let parsed = parse(fixture.bytes + fixture.bytes.prefix(100), at: fixture.time)
        #expect(records(parsed).count == 1)
        #expect(parsed.droppedBytes == 100)
    }
}
