import Foundation
import Testing

@testable import HelioProtocol

/// Port of the parts of ServicesTest.kt the app uses so far, plus damaged data.
@Suite struct ServicesTests {
    @Test func parsesServiceList() throws {
        let list = try ServiceList(reply: [UInt8](hex: "04 0300 2900 00 4700 01 8200 00"))
        #expect(list.contains(Endpoint.battery))
        #expect(list.requiresEncryption(Endpoint.time))
        #expect(!list.requiresEncryption(Endpoint.authentication))
        #expect(!list.contains(Endpoint.history))
    }

    @Test func rejectsDamagedServiceLists() throws {
        for hex in ["", "04", "05 0000", "04 0200 2900 00", "04 0100 2900 00 ff", "04 ffff 2900 00"] {
            let reply = try [UInt8](hex: hex)
            #expect(throws: StrapError.malformedReply(endpoint: 0)) { try ServiceList(reply: reply) }
        }
    }

    @Test func appliesServiceChange() throws {
        var list = ServiceList(endpoints: [0x0029: false])
        let added = try list.apply(change: [UInt8](hex: "05 01 1900 01"))
        #expect(added)
        #expect(list.requiresEncryption(0x0019))
        let removed = try list.apply(change: [UInt8](hex: "05 02 1900 00"))
        #expect(removed)
        #expect(!list.contains(0x0019))
        for other: [UInt8] in [[4, 1, 0, 0x29, 0, 0], [5, 1, 0x19], [5, 3, 0x19, 0, 1]] {
            let changed = list.apply(change: other)
            #expect(!changed)
        }
        #expect(list == ServiceList(endpoints: [0x0029: false]))
    }

    @Test func parsesBattery() throws {
        #expect(try BatteryInfo(payload: [4, 1, 0x53, 1]) == BatteryInfo(level: 83, isCharging: true))
        #expect(try BatteryInfo(payload: [4, 1, 0x53, 0]) == BatteryInfo(level: 83, isCharging: false))
        #expect(try BatteryInfo(payload: [5, 0, 0x28]) == BatteryInfo(level: 40, isCharging: nil))
        #expect(try BatteryInfo(payload: [4, 1, 100, 2]) == BatteryInfo(level: 100, isCharging: true))
    }

    @Test func impossibleBatteryValuesAreNoData() throws {
        #expect(try BatteryInfo(payload: [4, 1, 0xFF, 0xFF]) == BatteryInfo(level: nil, isCharging: nil))
        #expect(try BatteryInfo(payload: [4, 1, 50]) == BatteryInfo(level: 50, isCharging: nil))
        for payload: [UInt8] in [[], [4], [4, 1], [6, 1, 50]] {
            #expect(throws: StrapError.malformedReply(endpoint: 0x0029)) { try BatteryInfo(payload: payload) }
        }
    }

    @Test func readsPayloadMTU() {
        #expect(ConnectionCodec.payloadMTU([2, 20, 0]) == 20)
        #expect(ConnectionCodec.payloadMTU([2, 244, 0]) == 244)
        for payload: [UInt8] in [[2, 19, 0], [2, 245, 0], [2, 0, 1], [2, 20], [3, 20, 0], []] {
            #expect(ConnectionCodec.payloadMTU(payload) == nil)
        }
    }

    @Test func encodesTimeStruct() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        // 2026-10-16 09:30:15 in Berlin: UTC+2 is 8 quarter-hours, DST, Friday.
        let summer = Date(timeIntervalSince1970: 1_792_135_815)
        #expect(try TimeSync.timeStruct(summer, timeZone: berlin) == [UInt8](hex: "ea07 0a 10 09 1e 0f 05 00 08 08"))
        // 2026-12-20 23:59:59.500 in Berlin: UTC+1, no DST, Sunday.
        let winter = Date(timeIntervalSince1970: 1_797_807_599.5)
        #expect(try TimeSync.timeStruct(winter, timeZone: berlin) == [UInt8](hex: "ea07 0c 14 17 3b 3b 00 7d 00 04"))
        // West of Greenwich the offset is negative: -3:30.
        let newfoundland = try #require(TimeZone(identifier: "America/St_Johns"))
        #expect(TimeSync.timeStruct(winter, timeZone: newfoundland).last == UInt8(bitPattern: -14))
        #expect(TimeSync.setRequest(summer, timeZone: berlin).count == 12)
    }

    @Test func checksTimeReply() {
        #expect(throws: Never.self) { try TimeSync.verify([6, 1]) }
        #expect(throws: StrapError.rejected(endpoint: 0x0047, status: 0)) { try TimeSync.verify([6, 0]) }
        #expect(throws: StrapError.malformedReply(endpoint: 0x0047)) { try TimeSync.verify([6]) }
    }
}
