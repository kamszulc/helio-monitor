/// The closed list of what the app may send to the strap: the table "Commands the app may
/// send" in docs/en/ARCHITECTURE.md. `StrapSession` checks every message here before anything is written.
///
/// Extending the list needs an entry in that table, with a reason. Never add firmware, factory reset, unbind,
/// shutdown or pairing commands.
enum AllowedCommands {
    private enum Pattern {
        case exactly([UInt8])
        /// Commands with parameters: a fixed beginning and the possible total sizes.
        case starting([UInt8], sizes: ClosedRange<Int>)

        func matches(_ payload: [UInt8]) -> Bool {
            switch self {
            case .exactly(let bytes): payload == bytes
            case .starting(let prefix, let sizes): payload.starts(with: prefix) && sizes.contains(payload.count)
            }
        }
    }

    private static let channel: [UInt16: [Pattern]] = [
        Endpoint.services: [.exactly(ServiceList.request)],
        Endpoint.authentication: [
            // Key exchange and proof for a known key. Other commands on this endpoint pair and unbind.
            .starting(AuthHandshake.keyExchangePrefix, sizes: 52...52),
            .starting([AuthHandshake.proofCommand], sizes: 33...33),
        ],
        Endpoint.connection: [.exactly(ConnectionCodec.mtuQuery), .exactly(ConnectionCodec.pong)],
        Endpoint.battery: [.exactly(BatteryInfo.request)],
        Endpoint.time: [.starting([TimeSync.setCommand], sizes: 12...12)],
        // Alarms: version, list, then adding, replacing and deleting exactly one. Never 0B, which clears them all.
        Endpoint.alarms: [
            .exactly(AlarmCodec.versionRequest), .exactly(AlarmCodec.listRequest),
            .starting([AlarmCodec.add, 1], sizes: alarmWrite), .starting([AlarmCodec.replace, 1], sizes: alarmWrite),
            .starting([AlarmCodec.delete, 1], sizes: 3...3),
        ],
        // Live heart rate: close, open, keep-alive.
        Endpoint.liveControl: [.exactly([0x04, 0x00]), .exactly([0x04, 0x01]), .exactly([0x04, 0x02])],
        Endpoint.heartRate: [.exactly([0x03, 0x00]), .exactly([0x03, 0x01])],
        // Live steps: query, notifications off and on.
        Endpoint.steps: [.exactly([0x03]), .exactly([0x05, 0x00]), .exactly([0x05, 0x01])],
        // History: version, START (type, 8-byte time, optional flag), TRANSFER, and the only ACK known to
        // leave the data on the strap.
        Endpoint.history: [
            .exactly([0x00]), .starting([0x01], sizes: 10...11), .exactly([0x02]), .exactly([0x03, 0x01]),
        ],
    ]

    /// The command, the number of alarms and one record.
    private static let alarmWrite = 2 + AlarmCodec.recordSize...2 + AlarmCodec.recordSize

    /// `2A39`, used only when the channel has no live heart rate: start, stop, keep-alive.
    private static let heartRateControl: [[UInt8]] = [[0x15, 0x01, 0x01], [0x15, 0x01, 0x00], [0x16]]

    static func check(endpoint: UInt16, payload: [UInt8]) throws(StrapError) {
        guard channel[endpoint, default: []].contains(where: { $0.matches(payload) }) else {
            throw .commandNotAllowed
        }
    }

    /// Writes that do not go through the channel's messages. Data chunks on `0016` are checked as messages,
    /// before they are split.
    static func checkRaw(_ value: [UInt8], to characteristic: StrapCharacteristic) throws(StrapError) {
        let allowed =
            switch characteristic {
            case .channelControl: value == ChannelVersion.request
            case .channelData: ChannelAck(packet: value) != nil
            case .heartRateControl: heartRateControl.contains(value)
            case .historyData, .heartRateMeasurement, .firmwareRevision: false
            }
        guard allowed else { throw .commandNotAllowed }
    }
}
