/// Channel endpoints the app talks to (unstrap docs/protocol/01 §4). Ported from unstrap's `Services.kt` (MIT).
enum Endpoint {
    static let services: UInt16 = 0x0000
    static let alarms: UInt16 = 0x000F
    static let connection: UInt16 = 0x0015
    static let steps: UInt16 = 0x0016
    /// Opens and closes live heart rate; "OpenApp" in Zepp.
    static let liveControl: UInt16 = 0x001D
    static let battery: UInt16 = 0x0029
    static let time: UInt16 = 0x0047
    static let heartRate: UInt16 = 0x0048
    static let history: UInt16 = 0x004B
    static let authentication: UInt16 = 0x0082
}

/// The endpoints the strap offers and whether each one requires encryption.
struct ServiceList: Equatable, Sendable {
    static let request: [UInt8] = [0x03]
    private static let replyMarker: UInt8 = 0x04
    private static let changeMarker: UInt8 = 0x05

    private(set) var endpoints: [UInt16: Bool] = [:]

    init(endpoints: [UInt16: Bool] = [:]) { self.endpoints = endpoints }

    static func isReply(_ payload: [UInt8]) -> Bool { payload.first == replyMarker }

    /// `04 count(u16) { endpoint u16, requiresEncryption bool }*`
    init(reply: [UInt8]) throws(StrapError) {
        guard let parsed = try? Self.parse(reply) else { throw .malformedReply(endpoint: Endpoint.services) }
        endpoints = parsed
    }

    private static func parse(_ reply: [UInt8]) throws -> [UInt16: Bool]? {
        var reader = ByteReader(reply)
        guard try reader.u8() == replyMarker else { return nil }
        var endpoints: [UInt16: Bool] = [:]
        for _ in 0..<(try reader.u16()) {
            let endpoint = try reader.u16()
            endpoints[endpoint] = try reader.bool()
        }
        return reader.remaining == 0 ? endpoints : nil
    }

    func contains(_ endpoint: UInt16) -> Bool { endpoints[endpoint] != nil }

    func requiresEncryption(_ endpoint: UInt16) -> Bool { endpoints[endpoint] == true }

    /// Applies the strap's own `05 operation endpoint(u16) requiresEncryption` message: 1 adds the endpoint,
    /// 2 removes it. Returns false for anything else.
    mutating func apply(change: [UInt8]) -> Bool {
        guard change.count >= 4, change[0] == Self.changeMarker, let endpoint = try? change.u16(at: 2) else {
            return false
        }
        switch change[1] {
        case 1: endpoints[endpoint] = change.count > 4 && change[4] != 0
        case 2: endpoints[endpoint] = nil
        default: return false
        }
        return true
    }
}

/// Endpoint `0x0015`: payload size and the strap's keep-alive ping.
enum ConnectionCodec {
    static let mtuQuery: [UInt8] = [0x01]
    static let ping: UInt8 = 0x03
    static let pong: [UInt8] = [0x04]
    /// Used until the strap reports another size.
    static let defaultPayloadMTU = 20
    /// ATT MTU 23...247; Zepp ignores anything else.
    private static let validPayloadMTU = 20...244

    static func isMTUReport(_ payload: [UInt8]) -> Bool { payload.first == 0x02 }

    /// `02 n(u16)`, a reply or the strap's own message after a change.
    static func payloadMTU(_ payload: [UInt8]) -> Int? {
        guard isMTUReport(payload), let size = try? Int(payload.u16(at: 1)) else { return nil }
        return validPayloadMTU.contains(size) ? size : nil
    }
}

/// Endpoint `0x0029`. A value the strap does not report, or an impossible one, is nil.
public struct BatteryInfo: Equatable, Sendable {
    static let request: [UInt8] = [0x03]
    private static let hasChargeState: UInt8 = 0x01

    /// Percent, 0...100.
    public let level: Int?
    public let isCharging: Bool?

    public init(level: Int?, isCharging: Bool?) {
        self.level = level
        self.isCharging = isCharging
    }

    static func isReply(_ payload: [UInt8]) -> Bool { payload.first == 0x04 }

    /// `04 flags level [chargeState] ...` as a reply, the same with `05` when sent by the strap itself.
    init(payload: [UInt8]) throws(StrapError) {
        guard payload.count >= 3, payload[0] == 0x04 || payload[0] == 0x05 else {
            throw .malformedReply(endpoint: Endpoint.battery)
        }
        level = payload[2] <= 100 ? Int(payload[2]) : nil
        if payload[1] & Self.hasChargeState != 0, payload.count > 3 {
            // 1 = charging, 2 = full on the charger.
            isCharging = payload[3] <= 2 ? payload[3] != 0 : nil
        } else {
            isCharging = nil
        }
    }
}
