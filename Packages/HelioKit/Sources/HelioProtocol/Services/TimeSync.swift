import Foundation

/// Endpoint `0x0047`: the strap's clock (unstrap docs/protocol/01 §5.3).
enum TimeSync {
    static let setCommand: UInt8 = 0x05
    private static let replyMarker: UInt8 = 0x06

    static func setRequest(_ date: Date, timeZone: TimeZone) -> [UInt8] {
        [setCommand] + timeStruct(date, timeZone: timeZone)
    }

    /// The 11-byte local time: year(u16), month, day, hour, minute, second, day of week (0 = Sunday),
    /// milliseconds / 4, DST flag, UTC offset including DST in quarter-hours.
    static func timeStruct(_ date: Date, timeZone: TimeZone) -> [UInt8] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .weekday, .nanosecond], from: date)
        func byte(_ value: Int?) -> UInt8 { UInt8(clamping: value ?? 0) }
        let quarters = Int8(clamping: timeZone.secondsFromGMT(for: date) / (15 * 60))
        var writer = ByteWriter()
        writer.u16(UInt16(clamping: parts.year ?? 0))
        writer.append([byte(parts.month), byte(parts.day), byte(parts.hour), byte(parts.minute), byte(parts.second)])
        writer.u8(byte((parts.weekday ?? 1) - 1))
        writer.u8(byte((parts.nanosecond ?? 0) / 4_000_000))
        writer.u8(timeZone.isDaylightSavingTime(for: date) ? 0x08 : 0x00)
        writer.u8(UInt8(bitPattern: quarters))
        return writer.bytes
    }

    static func isReply(_ payload: [UInt8]) -> Bool { payload.first == replyMarker }

    /// `06 status`, 1 = the clock was set.
    static func verify(_ reply: [UInt8]) throws(StrapError) {
        guard isReply(reply), reply.count >= 2 else { throw .malformedReply(endpoint: Endpoint.time) }
        guard reply[1] == 0x01 else { throw .rejected(endpoint: Endpoint.time, status: reply[1]) }
    }
}
