import Foundation

/// An instant as history messages carry it: local date and time plus the UTC offset in quarter-hours,
/// daylight saving included (unstrap docs/protocol/02 §1.3).
public struct HistoryTime: Hashable, Sendable {
    static let wireSize = 8

    public let epochSeconds: Int
    private let quarters: Int8

    /// UTC offset in seconds at that instant.
    public var utcOffset: Int { Int(quarters) * 900 }

    public init(epochSeconds: Int, timeZone: TimeZone) {
        let offset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
        self.init(epochSeconds: epochSeconds, quarters: Int8(clamping: offset / 900))
    }

    private init(epochSeconds: Int, quarters: Int8) {
        self.epochSeconds = epochSeconds
        self.quarters = quarters
    }

    /// Nil when the bytes are not a real date, for example February 30 or month 0.
    init?(bytes: [UInt8]) {
        guard bytes.count == Self.wireSize, let year = try? bytes.u16(at: 0), let quarters = try? bytes.s8(at: 7),
            // UTC-12 to UTC+14.
            (-48...56).contains(quarters)
        else { return nil }
        let parts = DateComponents(
            year: Int(year), month: Int(bytes[2]), day: Int(bytes[3]), hour: Int(bytes[4]), minute: Int(bytes[5]),
            second: Int(bytes[6]))
        guard let local = Self.calendar.date(from: parts) else { return nil }
        self.init(epochSeconds: Int(local.timeIntervalSince1970) - Int(quarters) * 900, quarters: quarters)
        // Calendar moves an impossible date to a real one, which then reads differently.
        guard self.bytes == bytes else { return nil }
    }

    /// Year (u16), month, day, hour, minute, second, UTC offset (i8, quarter-hours).
    var bytes: [UInt8] {
        // Shifted by the offset that is sent, so the strap gets back exactly `epochSeconds`.
        let local = Date(timeIntervalSince1970: TimeInterval(epochSeconds + utcOffset))
        let parts = Self.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: local)
        var writer = ByteWriter()
        writer.u16(UInt16(clamping: parts.year ?? 0))
        for part in [parts.month, parts.day, parts.hour, parts.minute, parts.second] {
            writer.u8(UInt8(clamping: part ?? 0))
        }
        writer.u8(UInt8(bitPattern: quarters))
        return writer.bytes
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}
