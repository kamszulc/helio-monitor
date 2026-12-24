import Foundation
import HelioTestSupport
import Testing

@testable import HelioProtocol

/// Port of FetchCodecTest.kt, for the parts that are not parsers.
@Suite struct HistoryCodecTests {
    private func epoch(_ text: String) throws -> Int {
        Int(try Date(text, strategy: .iso8601).timeIntervalSince1970)
    }

    private func zone(_ name: String) throws -> TimeZone { try #require(TimeZone(identifier: name)) }

    private func start(_ time: String, _ zoneName: String) throws -> [UInt8] {
        HistoryCommand.start(.activity, since: HistoryTime(epochSeconds: try epoch(time), timeZone: try zone(zoneName)))
    }

    // MARK: Commands and time

    @Test func simpleCommands() {
        #expect(HistoryCommand.versionQuery == [0])
        #expect(HistoryCommand.transfer == [2])
        #expect(HistoryCommand.acknowledge == [3, 1])
    }

    @Test func startInSummerAndWinterTime() throws {
        // 13:45:30 in Warsaw, UTC+2 = 8 quarter-hours.
        let summer = try start("2026-07-15T11:45:30Z", "Europe/Warsaw")
        #expect(summer.hex == "0101ea07070f0d2d1e0801")
        let winter = try start("2026-01-01T23:00:00Z", "Europe/Warsaw")
        #expect(winter.hex == "0101ea070102000000" + "0401")
    }

    @Test(arguments: [("America/New_York", -20), ("Asia/Kolkata", 22), ("Asia/Kathmandu", 23)])
    func startWithOtherOffsets(zoneName: String, quarters: Int8) throws {
        #expect(try start("2026-01-02T05:00:00Z", zoneName)[9] == UInt8(bitPattern: quarters))
    }

    /// One second before and after both changes, and the hour that happens twice.
    @Test(arguments: [
        ("2026-03-29T00:59:59Z", "01:59:59", 4), ("2026-03-29T01:00:00Z", "03:00:00", 8),
        ("2026-10-25T00:30:00Z", "02:30:00", 8), ("2026-10-25T00:59:59Z", "02:59:59", 8),
        ("2026-10-25T01:00:00Z", "02:00:00", 4), ("2026-10-25T01:30:00Z", "02:30:00", 4),
    ])
    func timeAroundDaylightSavingChanges(utc: String, local: String, quarters: UInt8) throws {
        let time = HistoryTime(epochSeconds: try epoch(utc), timeZone: try zone("Europe/Warsaw"))
        let clock = time.bytes[4...6].map { $0 < 10 ? "0\($0)" : "\($0)" }.joined(separator: ":")
        #expect(clock == local)
        #expect(time.bytes[7] == quarters)
        #expect(time.utcOffset == Int(quarters) * 900)
        #expect(HistoryTime(bytes: time.bytes) == time)
    }

    @Test func timeOutsideQuarterHourOffsetsKeepsTheInstant() throws {
        // Warsaw used UTC+1:24 before 1915.
        let time = HistoryTime(epochSeconds: -2_000_000_000, timeZone: try zone("Europe/Warsaw"))
        #expect(HistoryTime(bytes: time.bytes)?.epochSeconds == -2_000_000_000)
    }

    @Test(arguments: [
        "ea07021e00000004", "ea07000100000004", "ea070d0100000004", "ea07010118000004", "ea070101003c0004",
        "ea07010100000060", "0000000000000000", "ffffffffffffffff", "ea0701010000",
    ])
    func impossibleTimesAreRejected(hex: String) throws {
        #expect(HistoryTime(bytes: try [UInt8](hex: hex)) == nil)
    }

    // MARK: Replies

    @Test func startReply() throws {
        let message = HistoryMessage(try [UInt8](hex: "100101d2040000ea070a100800000801"))
        guard case .started(let header) = message else {
            Issue.record("not a START reply")
            return
        }
        #expect(header.size == 1234)
        #expect(header.firstRecordTime.epochSeconds == (try epoch("2026-10-16T06:00:00Z")))
        #expect(header.firstRecordTime.utcOffset == 7200)
        #expect(header.isCompressed)
    }

    @Test func emptyStartReplyNeedsNoTime() throws {
        #expect(HistoryMessage(try [UInt8](hex: "10010100000000ea070a1008000008")) == .nothingNew)
        #expect(HistoryMessage(try [UInt8](hex: "100101000000000000000000000000")) == .nothingNew)
    }

    @Test func errorsAndMalformedReplies() throws {
        #expect(HistoryMessage([0x10, 1, 7]) == .failed(command: 1, status: .busy))
        #expect(HistoryMessage([0x10, 1, 200]) == .failed(command: 1, status: HistoryStatus(rawValue: 200)))
        for hex in ["", "10", "99", "11", "1001", "10010100", "10010101000000", "100101010000000000000000000000"] {
            #expect(HistoryMessage(try [UInt8](hex: hex)) == nil, "\(hex)")
        }
    }

    @Test func transferEndAckAndPush() throws {
        #expect(HistoryMessage([0x10, 2, 1]) == .transferred(crc32: nil))
        #expect(HistoryMessage(try [UInt8](hex: "10020178563412")) == .transferred(crc32: 0x1234_5678))
        #expect(HistoryMessage([0x10, 3, 1]) == .acknowledged)
        #expect(HistoryMessage([0x11, 5]) == .dataAvailable(.workoutSummary))
    }

    /// Shaped like replies of a real strap, firmware 3.20.0.1: without and with the optional last byte.
    @Test(arguments: ["10000103000300070101014801", "1000010300030007010101480101"])
    func versionReply(hex: String) throws {
        guard case .version(let version) = HistoryMessage(try [UInt8](hex: hex)) else {
            Issue.record("not a version reply")
            return
        }
        #expect(version.version == 3)
        #expect(version.supportedTypes == [HistoryType(rawValue: 7), .activity, .sleep])
    }

    @Test func versionReplyWithATruncatedList() throws {
        guard case .version(let version) = HistoryMessage(try [UInt8](hex: "10000103000300070101")) else {
            Issue.record("not a version reply")
            return
        }
        #expect(version.version == 3)
        #expect(version.supportedTypes == nil)
    }

    // MARK: Assembler

    @Test func assemblerJoinsPacketsAndWrapsTheIndex() throws {
        var assembler = HistoryAssembler(maximumSize: 1000)
        for index in 0..<600 { try assembler.append([UInt8(index % 256), UInt8(index % 251)]) }
        #expect(assembler.bytes == (0..<600).map { UInt8($0 % 251) })
    }

    @Test func assemblerFindsGaps() throws {
        var assembler = HistoryAssembler(maximumSize: 10)
        try assembler.append([0, 1])
        #expect(throws: HistoryError.packetGap(expected: 1, received: 2)) { try assembler.append([2, 2]) }
        var late = HistoryAssembler(maximumSize: 10)
        #expect(throws: HistoryError.packetGap(expected: 0, received: 1)) { try late.append([1, 2]) }
    }

    @Test func assemblerIgnoresRepeatedAndEmptyPackets() throws {
        var assembler = HistoryAssembler(maximumSize: 10)
        for packet: [UInt8] in [[0, 1], [0, 1], [], [1, 2]] { try assembler.append(packet) }
        #expect(assembler.bytes == [1, 2])
        // The same index with other data is not a repetition.
        #expect(throws: HistoryError.packetGap(expected: 2, received: 1)) { try assembler.append([1, 3]) }
    }

    @Test func assemblerHasALimit() throws {
        var assembler = HistoryAssembler(maximumSize: 2)
        try assembler.append([0, 1, 2])
        #expect(throws: HistoryError.tooLarge) { try assembler.append([1, 3]) }
    }

    // MARK: Decompression

    @Test func inflate() throws {
        let data = (0..<200_000).map { UInt8(truncatingIfNeeded: $0 / 7) }
        let packed = SimulatedHistory.compress(data)
        #expect(try Inflate.decompress(packed, maximumSize: data.count) == data)
        #expect(throws: HistoryError.tooLarge) { try Inflate.decompress(packed, maximumSize: data.count - 1) }
        #expect(throws: HistoryError.decompressionFailed) {
            try Inflate.decompress(Array(packed.dropLast(5)), maximumSize: data.count)
        }
        #expect(throws: HistoryError.decompressionFailed) { try Inflate.decompress([], maximumSize: 10) }
        #expect(throws: HistoryError.decompressionFailed) { try Inflate.decompress([1, 2, 3], maximumSize: 10) }
        #expect(try Inflate.decompress(SimulatedHistory.compress([]), maximumSize: 10) == [])
    }

    @Test func inflateStopsEarlyOnABomb() {
        let bomb = SimulatedHistory.compress([UInt8](repeating: 0, count: 20_000_000))
        #expect(bomb.count < 100_000)
        #expect(throws: HistoryError.tooLarge) { try Inflate.decompress(bomb, maximumSize: 1_000_000) }
    }
}
