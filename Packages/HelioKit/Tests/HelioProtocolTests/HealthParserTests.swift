import Foundation
import HelioTestSupport
import Testing

@testable import HelioProtocol

/// Port of RecordParsersTest.kt and more. All data is synthetic or from unstrap's tests.
@Suite struct HealthParserTests {
    static let t0 = 1_790_000_000
    static let now = Date(timeIntervalSince1970: TimeInterval(t0 + 30 * 86_400))

    static let types: [HistoryType] = [
        .activity, .activityExtended, .sleep, .secondHeartRate, .secondHeartRateV2, .hrvRMSSD, .hrvSDNN,
        .restingHeartRate, .restingHeartRateRealtime, .dailyMaxHeartRate, .spo2Single, .spo2Sleep, .stressSingle,
        .stressAllDay, .skinTemperature, .sleepBreathRate, .pai,
    ]

    private var t0: Int { Self.t0 }

    private func parse(
        _ type: HistoryType, _ payload: [UInt8], recordSize: Int? = nil, at time: Int = t0, now: Date = now
    ) -> ParsedHistory {
        HealthParser.parse(
            HistoryChunk(
                type: type, firstRecordTime: HistoryTime(epochSeconds: time, timeZone: .gmt), payload: payload,
                recordSize: recordSize),
            timeZone: .gmt, now: now)
    }

    private func u16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    private func u32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    private func f32(_ value: Float) -> [UInt8] { u32(Int(value.bitPattern)) }
    private func bytes(_ count: Int, _ value: UInt8) -> [UInt8] { Array(repeating: value, count: count) }

    private func reason(_ parsed: ParsedHistory) -> UnreadableHistory.Reason? {
        if case .unreadable(let history) = parsed.records { history.reason } else { nil }
    }

    // MARK: - Every type

    /// A valid payload of one record (three blocks or minutes where the type has no single records).
    private func sample(_ type: HistoryType) -> [UInt8] {
        switch type {
        case .activity: [0x70, 56, 8, 87, 5, 0, 0, 0]
        case .activityExtended: [1, 0, 2, 10, 20, 30, 40, 0, 90, 5] + u16(7000)
        case .sleep: SleepFixture(time: t0, belongTime: t0).bytes
        case .secondHeartRate: u32(t0) + [80]
        case .secondHeartRateV2: u32(t0) + u16(3) + [60, 61, 0xFF]
        case .hrvRMSSD: u32(t0) + [4, 48]
        case .hrvSDNN: u32(t0) + [4] + u32(6056)
        case .restingHeartRate, .dailyMaxHeartRate: u32(t0) + [4, 60]
        case .restingHeartRateRealtime: u32(t0) + [8, 55, 57, 2]
        case .spo2Single: [2] + u32(t0) + [99] + bytes(60, 96)
        case .spo2Sleep: [2] + u32(t0) + [93, 4] + bytes(24, 1)
        case .stressSingle: u32(t0) + [42]
        case .stressAllDay: [42]
        case .skinTemperature: u16(0x7FFF) + u16(3345) + bytes(4, 0x5A)
        case .sleepBreathRate: u32(t0) + [4, 14, 20, 1]
        case .pai: paiPayload(version: 5)
        default: []
        }
    }

    @Test(arguments: types) func validRecord(_ type: HistoryType) throws {
        let parsed = parse(type, sample(type))
        #expect(parsed.records.count == (type == .secondHeartRateV2 ? 2 : 1))
        #expect(!parsed.isIncomplete)
        #expect(try #require(parsed.nextCursor) > t0)
    }

    @Test(arguments: types) func empty(_ type: HistoryType) {
        let parsed = parse(type, [])
        #expect(parsed.records.count == 0)
        #expect(parsed.nextCursor == nil)
        #expect(!parsed.isIncomplete)
    }

    @Test(arguments: types) func truncatedRecordIsReported(_ type: HistoryType) {
        let whole = sample(type)
        for length in 1..<max(whole.count, 2) where length < whole.count {
            let parsed = parse(type, Array(whole.prefix(length)))
            #expect(parsed.isIncomplete, "\(length) bytes")
            #expect(parsed.records.count == 0, "\(length) bytes")
            #expect(parsed.nextCursor == nil, "\(length) bytes")
        }
    }

    @Test(arguments: types) func onlyFFIsNoData(_ type: HistoryType) {
        for count in [1, 5, 12, 594, 1200] {
            let parsed = parse(type, bytes(count, 0xFF))
            #expect(parsed.records.count == 0)
            // Never past the last hour, or real data would be skipped later.
            #expect((parsed.nextCursor ?? 0) <= Int(Self.now.timeIntervalSince1970) - 3600)
        }
    }

    @Test(arguments: types) func extremeBytesNeverCrashOrMoveTheCursorIntoTheFuture(_ type: HistoryType) {
        let limit = Int(Self.now.timeIntervalSince1970) + 86_400 + 1
        let garbage = (0..<700).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
        for zone in ["UTC", "Pacific/Kiritimati", "America/St_Johns"] {
            for source in [garbage, bytes(700, 0), bytes(700, 0x7F), bytes(700, 0x80), bytes(700, 0xFE)] {
                for length in Array(0...70) + [594, 600, 700] {
                    for body in [Array(source.prefix(length)), u32(t0) + source.prefix(length)] {
                        for size in [nil, 0, 3, 4, 8] {
                            let chunk = HistoryChunk(
                                type: type, firstRecordTime: HistoryTime(epochSeconds: t0, timeZone: .gmt),
                                payload: body, recordSize: size)
                            let parsed = HealthParser.parse(
                                chunk, timeZone: TimeZone(identifier: zone)!, now: Self.now)
                            #expect((parsed.nextCursor ?? 0) <= limit)
                        }
                    }
                }
            }
        }
    }

    @Test func unknownTypeKeepsTheBytes() {
        let parsed = parse(HistoryType(rawValue: 200), [1, 2, 3])
        #expect(reason(parsed) == .unsupportedType)
        #expect(parsed.nextCursor == nil)
        #expect(parsed.isIncomplete)
        guard case .unreadable(let history) = parsed.records else { return }
        #expect(history.chunk.payload == [1, 2, 3])
        #expect(history.chunk.type.rawValue == 200)
    }

    @Test func recordsWithImpossibleTimesAreSkipped() {
        // Never set, far future, good.
        let payload = u32(0) + [0, 50] + u32(0xFFFF_FF00) + [0, 51] + u32(t0) + [0, 52]
        let parsed = parse(.restingHeartRate, payload)
        #expect(parsed.records == .restingHeartRate([DailyHeartRate(time: t0, utcOffset: 0, heartRate: 52)]))
        #expect(parsed.skippedRecords == 2)
        #expect(parsed.nextCursor == t0 + 1)
        #expect(reason(parse(.restingHeartRate, u32(0) + [0, 50])) == .implausibleTime)
        #expect(reason(parse(.stressAllDay, [10], at: 1000)) == .implausibleTime)
    }

    // MARK: - Minutes

    @Test func activityOfEightBytes() {
        let payload: [UInt8] = [
            0x73, 0, 0, 255, 5, 0, 0, 0, 0x70, 56, 8, 87, 9, 8, 7, 6, 0x7E, 1, 255, 254, 0, 0, 0, 0,
        ]
        let parsed = parse(.activity, payload, recordSize: 8)
        guard case .activity(let minutes) = parsed.records, minutes.count == 3 else {
            Issue.record("\(parsed)")
            return
        }
        #expect(minutes[0].kind == .notWorn)
        #expect(minutes[0].isWorn == false)
        #expect(minutes[0].heartRate == nil)
        #expect(minutes[0].steps == 0)
        #expect(
            minutes[1]
                == ActivityMinute(
                    time: t0 + 60, rawMode: 0x70, intensity: 56, steps: 8, heartRate: 87, rawSleep: [9, 8, 7, 6]))
        #expect(minutes[1].kind == .still)
        #expect(minutes[1].isWorn == true)
        // An unknown mode does not mean "worn".
        #expect(minutes[2].kind == nil)
        #expect(minutes[2].isWorn == nil)
        #expect(minutes[2].steps == nil)
        #expect(minutes[2].heartRate == nil)
        #expect(parsed.nextCursor == t0 + 180)
    }

    @Test func activityOfFourBytes() {
        let parsed = parse(.activity, [1, 40, 12, 72, 3, 0, 0, 254, 9], recordSize: 4)
        #expect(
            parsed.records
                == .activity([
                    ActivityMinute(time: t0, rawMode: 1, intensity: 40, steps: 12, heartRate: 72, rawSleep: []),
                    ActivityMinute(time: t0 + 60, rawMode: 3, intensity: 0, steps: 0, heartRate: nil, rawSleep: []),
                ]))
        #expect(parsed.droppedBytes == 1)
        #expect(parsed.isIncomplete)
        #expect(reason(parse(.activity, bytes(12, 1), recordSize: 6)) == .unknownLayout)
    }

    @Test func minutesNotWrittenYetDoNotMoveTheCursor() {
        let minute: [UInt8] = [0x70, 1, 2, 60, 5, 0, 0, 0]
        let parsed = parse(.activity, minute + bytes(8, 0xFF) + minute + bytes(16, 0xFF), recordSize: 8)
        guard case .activity(let minutes) = parsed.records else { return }
        #expect(minutes.map(\.time) == [t0, t0 + 120])
        #expect(parsed.nextCursor == t0 + 180)
        #expect(!parsed.isIncomplete)
    }

    @Test func emptyMinutesArePassedOverOnlyWhenOld() {
        let hours = bytes(120, 0xFF)
        #expect(parse(.stressAllDay, hours).nextCursor == t0 + 7200)
        let justNow = Date(timeIntervalSince1970: TimeInterval(t0 + 7200))
        #expect(parse(.stressAllDay, hours, now: justNow).nextCursor == t0 + 3600)
        let recent = Date(timeIntervalSince1970: TimeInterval(t0 + 600))
        #expect(parse(.stressAllDay, bytes(10, 0xFF), now: recent).nextCursor == nil)
    }

    @Test func activityExtended() {
        let record: [UInt8] = [1, 0, 2, 10, 20, 30, 40, 0, 90, 5] + u16(7000)
        let parsed = parse(.activityExtended, record + [1, 0] + bytes(10, 0xFF))
        guard case .activityExtended(let minutes) = parsed.records, minutes.count == 2 else {
            Issue.record("\(parsed)")
            return
        }
        #expect(minutes[0].floors == 2)
        #expect(minutes[0].sitDuration == 0)
        #expect(minutes[0].steps == 90)
        #expect(minutes[0].distanceCentimetres == 7000)
        #expect(minutes[1].time == t0 + 60)
        #expect(minutes[1].steps == nil)
        #expect(minutes[1].distanceCentimetres == nil)
        #expect(parsed.nextCursor == t0 + 120)
        #expect(reason(parse(.activityExtended, record + record.dropLast())) == .wrongLength)
    }

    @Test func skinTemperature() {
        func record(_ ambient: Int, _ skin: Int) -> [UInt8] { u16(ambient) + u16(skin) + bytes(4, 0x5A) }
        let parsed = parse(
            .skinTemperature, record(0x7FFF, 3345) + record(0x7FFF, 0x7FFF) + record(2150, 1999) + record(-50, 4200))
        #expect(
            parsed.records
                == .skinTemperature([
                    SkinTemperatureMinute(time: t0, skinCelsius: 33.45, ambientCelsius: nil),
                    SkinTemperatureMinute(time: t0 + 120, skinCelsius: nil, ambientCelsius: 21.5),
                    SkinTemperatureMinute(time: t0 + 180, skinCelsius: 42, ambientCelsius: -0.5),
                ]))
        #expect(parsed.nextCursor == t0 + 240)
    }

    @Test func stress() {
        let single = parse(.stressSingle, u32(t0) + [42] + u32(t0 + 9) + [0])
        #expect(single.records == .stress([StressSample(time: t0, stress: 42, isAllDay: false)]))
        #expect(single.nextCursor == t0 + 10)
        #expect(reason(parse(.stressSingle, u32(t0) + [42, 1, 2, 3, 4])) == .wrongLength)

        let allDay = parse(.stressAllDay, [1, 0, 0xFF, 101, 100])
        #expect(
            allDay.records
                == .stress([
                    StressSample(time: t0, stress: 1, isAllDay: true),
                    StressSample(time: t0 + 240, stress: 100, isAllDay: true),
                ]))
        #expect(allDay.nextCursor == t0 + 300)
    }

    // MARK: - Heart rate

    @Test func secondHeartRate() {
        let parsed = parse(.secondHeartRate, u32(t0) + [80] + u32(t0 + 1) + [255] + [1])
        #expect(parsed.records == .heartRate([SecondHeartRate(time: t0, heartRate: 80)]))
        #expect(parsed.nextCursor == t0 + 2)
        #expect(parsed.droppedBytes == 1)
    }

    @Test func secondHeartRateBlocks() {
        let payload =
            u32(t0) + u16(6) + [60, 0, 61, 29, 0xFF, 0xFF] + u32(t0 + 100) + u16(0)
            // Repeats second t0 + 2; the later value counts.
            + u32(t0 + 2) + u16(3) + [70, 220, 221]
        let parsed = parse(.secondHeartRateV2, payload)
        #expect(
            parsed.records
                == .heartRate([
                    SecondHeartRate(time: t0, heartRate: 60), SecondHeartRate(time: t0 + 2, heartRate: 70),
                    SecondHeartRate(time: t0 + 3, heartRate: 220),
                ]))
        #expect(parsed.nextCursor == t0 + 5)
        #expect(!parsed.isIncomplete)
    }

    @Test func secondHeartRatePaddingAndDamage() {
        let padding = u32(t0) + u16(3) + bytes(3, 0xFF)
        let recent = Date(timeIntervalSince1970: TimeInterval(t0 + 60))
        #expect(parse(.secondHeartRateV2, padding, now: recent).nextCursor == nil)
        #expect(parse(.secondHeartRateV2, padding).nextCursor == t0 + 3)
        #expect(reason(parse(.secondHeartRateV2, u32(t0) + u16(10) + [60])) == .wrongLength)
        #expect(reason(parse(.secondHeartRateV2, u32(5) + u16(1) + [60])) == .implausibleTime)
        let mixed = parse(.secondHeartRateV2, u32(5) + u16(1) + [60] + u32(t0) + u16(1) + [61] + [9])
        #expect(mixed.records == .heartRate([SecondHeartRate(time: t0, heartRate: 61)]))
        #expect(mixed.skippedRecords == 1)
        #expect(mixed.droppedBytes == 1)
    }

    @Test func restingAndMaximumHeartRate() {
        let payload = u32(t0) + [0xF8, 30] + u32(t0 + 5) + [100, 220] + u32(t0 + 6) + [0, 29] + u32(t0 + 7) + [0, 0]
        let expected = [
            DailyHeartRate(time: t0, utcOffset: -7200, heartRate: 30),
            DailyHeartRate(time: t0 + 5, utcOffset: nil, heartRate: 220),
        ]
        #expect(parse(.restingHeartRate, payload).records == .restingHeartRate(expected))
        #expect(parse(.dailyMaxHeartRate, payload).records == .dailyMaxHeartRate(expected))
        // The records without a value were read, so they are not fetched again.
        #expect(parse(.restingHeartRate, payload).nextCursor == t0 + 8)

        let realtime = parse(
            .restingHeartRateRealtime,
            u32(t0) + [8, 55, 57, 2] + u32(t0 + 1) + [8, 0, 57, 2] + u32(t0 + 2) + [8, 255, 0, 2])
        #expect(
            realtime.records
                == .restingHeartRateRealtime([
                    RealtimeRestingHeartRate(time: t0, utcOffset: 7200, heartRate: 55, baseline: 57, rawLevel: 2),
                    RealtimeRestingHeartRate(time: t0 + 1, utcOffset: 7200, heartRate: nil, baseline: 57, rawLevel: 2),
                ]))
    }

    @Test func heartRateVariability() throws {
        let rmssd = parse(
            .hrvRMSSD, u32(t0) + [4, 48] + u32(t0 + 1) + [4, 0] + u32(t0 + 2) + [4, 255] + u32(t0 + 3) + [4])
        #expect(rmssd.records == .hrvRMSSD([HRVSample(time: t0, utcOffset: 3600, milliseconds: 48)]))
        #expect(rmssd.droppedBytes == 5)
        #expect(rmssd.nextCursor == t0 + 3)

        // unstrap's example: UTC+4, 60.56 ms.
        let time = 1_792_106_880
        let sdnn = parse(.hrvSDNN, try [UInt8](hex: "8061d16a10a8170000"), at: time)
        #expect(sdnn.records == .hrvSDNN([HRVSample(time: time, utcOffset: 14_400, milliseconds: 60.56)]))
        let invalid = parse(.hrvSDNN, u32(t0) + [0] + u32(0) + u32(t0) + [0] + u32(0xFFFF_FFFF))
        #expect(invalid.records == .hrvSDNN([]))
    }

    // MARK: - SpO2 and breathing

    @Test func spo2WithoutVersion() {
        let payload =
            u32(t0) + [0x80 | 97] + u32(t0 + 60) + [79] + u32(t0 + 120) + [127] + u32(t0 + 180) + [0]
            + u32(t0 + 240) + [80]
        let parsed = parse(.spo2Single, payload)
        #expect(
            parsed.records
                == .spo2([
                    SpO2Reading(time: t0, percent: 97, isAutomatic: true, precedingSamples: []),
                    SpO2Reading(time: t0 + 240, percent: 80, isAutomatic: false, precedingSamples: []),
                ]))
        #expect(parsed.nextCursor == t0 + 241)

        // A time whose first byte happens to be 2 is not a version.
        let time = (t0 & ~0xFF) | 2
        #expect(parse(.spo2Single, u32(time) + [96], at: time).records.count == 1)
    }

    @Test func spo2WithVersion() {
        #expect(parse(.spo2Single, [1] + u32(t0) + [95]).records.count == 1)

        let two = parse(.spo2Single, [2] + u32(t0) + [99, 0, 98] + bytes(58, 0) + u32(t0 + 600) + [98] + bytes(60, 0))
        guard case .spo2(let readings) = two.records, readings.count == 2 else {
            Issue.record("\(two)")
            return
        }
        #expect(readings[0].precedingSamples.count == 60)
        #expect(readings[0].precedingSamples[..<3] == [nil, 98, nil])
        #expect(readings[1].time == t0 + 600)

        #expect(reason(parse(.spo2Single, [7] + u32(t0) + [95])) == .unsupportedVersion(7))
        #expect(reason(parse(.spo2Sleep, [3] + u32(t0) + [95, 1])) == .unsupportedVersion(3))
        #expect(reason(parse(.spo2Single, [2] + u32(5) + [95])) == .unknownLayout)
    }

    @Test func sleepSpO2() {
        #expect(
            parse(.spo2Sleep, u32(t0) + [94, 10]).records
                == .sleepSpO2([SleepSpO2Sample(time: t0, percent: 94, rawDuration: 10, rawDetails: [])]))
        let details = bytes(6, 1) + bytes(6, 2) + bytes(8, 3) + bytes(4, 4)
        let two = parse(.spo2Sleep, [2] + u32(t0) + [93, 4] + details + u32(t0 + 1) + [101, 4] + details)
        #expect(
            two.records == .sleepSpO2([SleepSpO2Sample(time: t0, percent: 93, rawDuration: 4, rawDetails: details)]))
    }

    @Test func breathRate() {
        let payload = u32(t0) + [4, 14, 20, 1] + u32(t0 + 1) + [4, 0, 20, 1] + u32(t0 + 2) + [4, 61, 20, 1]
        #expect(
            parse(.sleepBreathRate, payload).records
                == .breathRate([
                    BreathRateSample(
                        time: t0, utcOffset: 3600, breathsPerMinute: 14, rawSignalToNoise: 20, rawChannel: 1)
                ]))
    }

    // MARK: - PAI

    private func paiPayload(
        version: UInt8, time: Int? = nil, total: Float = 99.25, maximum: Int = 190
    ) -> [UInt8] {
        var data: [UInt8] = [version] + u32(time ?? t0) + u32(8)
        for index in 0..<7 { data += f32(Float(index) + 0.5) }
        data += f32(1.5) + f32(2.5) + f32(3.5) + u16(10) + u16(20) + u16(30) + f32(7.5) + f32(total)
        data += u16(55) + u16(maximum) + [3, 1]
        if version >= 2 { for index in 0..<7 { data += f32(10 + Float(index)) } }
        if version >= 4 { data += [1, 35] }
        if version >= 5 { data += [100, 130, 160] }
        return data
    }

    private func pai(_ parsed: ParsedHistory) throws -> PAIRecord {
        guard case .pai(let records) = parsed.records else { throw CancellationError() }
        return try #require(records.first)
    }

    @Test func paiVersions() throws {
        let one = try pai(parse(.pai, paiPayload(version: 1)))
        #expect(one.time == t0)
        #expect(one.utcOffset == 7200)
        #expect(one.total == 99.25)
        #expect(one.daily == 7.5)
        #expect(one.activityScores == [0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5])
        #expect(one.medium == PAIRecord.Zone(pai: 2.5, minutes: 20, limit: nil))
        #expect(one.restingHeartRate == 55)
        #expect(one.maxHeartRate == 190)
        #expect(one.nextActivityScores.isEmpty)
        #expect(one.age == nil)

        let parsed = parse(.pai, paiPayload(version: 5))
        let five = try pai(parsed)
        #expect(five.nextActivityScores.last == 16)
        #expect(five.age == 35)
        #expect(five.high == PAIRecord.Zone(pai: 3.5, minutes: 30, limit: 160))
        #expect(parsed.nextCursor == t0 + 1)
    }

    /// Seen on firmware 3.27.0.1: one reply holds all days, not one.
    @Test func paiOfSeveralDays() throws {
        let days = (0..<3).flatMap { paiPayload(version: 5, time: t0 + $0 * 86_400, total: Float(50 + $0)) }
        let now = Date(timeIntervalSince1970: TimeInterval(t0 + 3 * 86_400))
        let chunk = HistoryChunk(
            type: .pai, firstRecordTime: HistoryTime(epochSeconds: t0, timeZone: .gmt), payload: days)
        let parsed = HealthParser.parse(chunk, now: now)
        guard case .pai(let records) = parsed.records else { throw CancellationError() }
        #expect(records.map(\.time) == [t0, t0 + 86_400, t0 + 2 * 86_400])
        #expect(records.map(\.total) == [50, 51, 52])
        #expect(parsed.nextCursor == t0 + 2 * 86_400 + 1)
        #expect(!parsed.isIncomplete)

        // A cut-off last record does not cost the whole ones; one from the future does not move the cursor.
        let cut = parse(.pai, paiPayload(version: 5) + paiPayload(version: 5).prefix(60))
        #expect(cut.droppedBytes == 60)
        #expect(cut.nextCursor == t0 + 1)
        let future = parse(.pai, paiPayload(version: 5) + paiPayload(version: 5, time: t0 + 400 * 86_400))
        #expect(future.skippedRecords == 1)
        #expect(future.nextCursor == t0 + 1)
    }

    @Test func paiDamage() throws {
        #expect(reason(parse(.pai, Array(paiPayload(version: 5).prefix(80)))) == .wrongLength)
        #expect(reason(parse(.pai, paiPayload(version: 6))) == .unsupportedVersion(6))
        for total in [Float.nan, .infinity, -1, .greatestFiniteMagnitude] {
            let record = try pai(parse(.pai, paiPayload(version: 1, total: total, maximum: 0xFFFF)))
            #expect(record.total == nil)
            #expect(record.maxHeartRate == nil)
        }
        #expect(parse(.pai, paiPayload(version: 1) + [0]).droppedBytes == 1)
    }

    // MARK: - With the client

    @Test(.timeLimit(.minutes(1))) func fetchesEveryMinuteOnce() async throws {
        let key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        let strap = SimulatedStrap(authKey: key)
        let session = StrapSession(transport: strap, authKey: key)
        let history = SimulatedHistory()
        let minutes = (0..<25).map {
            SimulatedHistory.Record(time: t0 + $0 * 60, bytes: [0x70, 1, UInt8($0), 60, 0, 0, 0, 0])
        }
        // The last two minutes are not written yet.
        let blank = (25..<27).map { SimulatedHistory.Record(time: t0 + $0 * 60, bytes: bytes(8, 0xFF)) }
        await history.set(.activity, records: minutes + blank)
        await history.install(on: strap)
        try await session.connect()

        let (stream, sink) = AsyncStream.makeStream(of: ActivityMinute.self)
        let now = Date(timeIntervalSince1970: TimeInterval(t0 + 27 * 60))
        let result = try await HistoryClient(session: session).fetch(.activity, since: t0, timeZone: .gmt) { chunk in
            let parsed = HealthParser.parse(chunk, timeZone: .gmt, now: now)
            if case .activity(let records) = parsed.records {
                for record in records { sink.yield(record) }
            }
            return parsed.nextCursor
        }
        sink.finish()
        var steps: [Int?] = []
        for await minute in stream { steps.append(minute.steps) }
        #expect(steps == Array(0..<25))
        #expect(result.cursor == t0 + 25 * 60)
    }
}
