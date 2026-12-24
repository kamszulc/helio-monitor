import Foundation

/// Messages of live heart rate (unstrap docs/protocol/01 §5.6). Ported from unstrap's `Services.kt` (MIT).
enum HeartRateCodec {
    /// `0x001D`, `04 (state - 1)` with Zepp 10.10.5's states 1 close, 2 open, 3 keep-alive. The strap answers
    /// with `05 xx`; no value of `xx` is treated as an error, so nothing waits for it.
    static let open: [UInt8] = [0x04, 0x01]
    static let close: [UInt8] = [0x04, 0x00]
    static let keepAlive: [UInt8] = [0x04, 0x02]

    /// `0x0048`.
    static let subscribe: [UInt8] = [0x03, 0x01]
    static let unsubscribe: [UInt8] = [0x03, 0x00]

    /// `180D/2A39`, for straps without live heart rate in the channel.
    static let legacyStart: [UInt8] = [0x15, 0x01, 0x01]
    static let legacyStop: [UInt8] = [0x15, 0x01, 0x00]
    static let legacyKeepAlive: [UInt8] = [0x16]

    /// One message about the heart rate; nil `bpm` means the strap has no reading (not worn, still measuring).
    struct Reading: Equatable, Sendable {
        let bpm: Int?

        init(value: Int) { bpm = (1...250).contains(value) ? value : nil }
    }

    static func isSubscribeReply(_ payload: [UInt8]) -> Bool { payload.first == 0x04 }

    static func isSubscribed(_ reply: [UInt8]) -> Bool { reply.count >= 2 && reply[1] == 0x01 }

    /// `05 hr(u16)` on `0x0048`; nil for any other message.
    static func push(_ payload: [UInt8]) -> Reading? {
        guard payload.first == 0x05, let value = try? payload.u16(at: 1) else { return nil }
        return Reading(value: Int(value))
    }

    /// The standard Bluetooth heart rate measurement (`2A37`): flags, then u8 or (flags bit 0) u16.
    static func measurement(_ value: [UInt8]) -> Reading? {
        guard let flags = value.first else { return nil }
        let wide = flags & 0x01 != 0
        guard let bpm = wide ? (try? value.u16(at: 1)).map(Int.init) : (try? value.u8(at: 1)).map(Int.init) else {
            return nil
        }
        // Bit 2: the sensor detects contact; bit 1: it has contact. Without contact the value is not valid.
        let offBody = flags & 0x04 != 0 && flags & 0x02 == 0
        return Reading(value: offBody ? 0 : bpm)
    }
}

/// Today's running totals since local midnight. Distance and calories are nil when the strap leaves them out.
public struct LiveSteps: Equatable, Sendable {
    public let steps: Int
    public let distanceMeters: Int?
    public let calories: Int?

    public init(steps: Int, distanceMeters: Int?, calories: Int?) {
        self.steps = steps
        self.distanceMeters = distanceMeters
        self.calories = calories
    }
}

/// Endpoint `0x0016`. Ported from unstrap's `Services.kt` (MIT).
enum StepsCodec {
    static let query: [UInt8] = [0x03]
    static let notifyOn: [UInt8] = [0x05, 0x01]
    static let notifyOff: [UInt8] = [0x05, 0x00]

    /// The totals in a query reply (`04 01 record`) or a push (`07 record`); nil for any other message.
    static func totals(_ payload: [UInt8]) -> LiveSteps? {
        switch payload.first {
        case 0x04 where payload.count > 1 && payload[1] == 0x01: record(Array(payload.dropFirst(2)))
        case 0x07: record(Array(payload.dropFirst()))
        default: nil
        }
    }

    /// `flags u8, steps u32, [bit0: running u32], [bit1: walking u32], [bit2+3: distance u32, kcal u32], ...`
    private static func record(_ bytes: [UInt8]) -> LiveSteps? {
        var reader = ByteReader(bytes)
        guard let flags = try? reader.u8(), let steps = try? reader.u32() else { return nil }
        var distance: Int?
        var calories: Int?
        let skipped = Int((flags & 0x01) + (flags >> 1 & 0x01)) * 4
        if flags & 0x0C == 0x0C, (try? reader.bytes(skipped)) != nil, reader.remaining >= 8 {
            distance = (try? reader.u32()).map(Int.init)
            calories = (try? reader.u32()).map(Int.init)
        }
        return LiveSteps(steps: Int(steps), distanceMeters: distance, calories: calories)
    }
}
