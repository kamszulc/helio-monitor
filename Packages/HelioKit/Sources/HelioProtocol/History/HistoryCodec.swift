/// Messages on endpoint `0x004B` (unstrap docs/protocol/02 §1). Ported from unstrap's `FetchCodec.kt` (MIT).
enum HistoryCommand {
    static let versionQuery: [UInt8] = [0x00]
    static let transfer: [UInt8] = [0x02]
    /// Closes an exchange. Always with parameter 1: the strap ignores a bare `03`, and only `03 01` is known to
    /// delete nothing.
    static let acknowledge: [UInt8] = [0x03, 0x01]

    /// Asks for data of `type` recorded at `since` or later.
    static func start(_ type: HistoryType, since: HistoryTime) -> [UInt8] {
        // The last byte is a flag Zepp sets for all health data.
        [0x01, type.rawValue] + since.bytes + [0x01]
    }

    /// Whether `payload` is the strap's answer to `command`.
    static func isReply(_ payload: [UInt8], to command: [UInt8]) -> Bool {
        payload.count >= 3 && payload[0] == HistoryMessage.replyMarker && payload[1] == command.first
    }
}

/// The strap's result codes (unstrap docs/protocol/02 §1.4).
public struct HistoryStatus: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let success = HistoryStatus(rawValue: 1)
    public static let unknownCommand = HistoryStatus(rawValue: 2)
    public static let invalidParameter = HistoryStatus(rawValue: 3)
    public static let operationFailed = HistoryStatus(rawValue: 4)
    /// An earlier START was not closed with an ACK.
    public static let invalidState = HistoryStatus(rawValue: 5)
    public static let packetIndexError = HistoryStatus(rawValue: 6)
    public static let busy = HistoryStatus(rawValue: 7)
    public static let checksumMismatch = HistoryStatus(rawValue: 8)
    public static let unauthorized = HistoryStatus(rawValue: 11)
    public static let compressionFailed = HistoryStatus(rawValue: 12)
    public static let decompressionFailed = HistoryStatus(rawValue: 13)
    public static let sizeMismatch = HistoryStatus(rawValue: 14)
    public static let timeout = HistoryStatus(rawValue: 50)
    /// The strap is charging quickly and serves no history.
    public static let fastRecharge = HistoryStatus(rawValue: 51)

    /// Statuses that may be gone at the next attempt.
    var isTemporary: Bool {
        [
            .operationFailed, .invalidState, .packetIndexError, .busy, .checksumMismatch, .compressionFailed,
            .decompressionFailed, .sizeMismatch, .timeout,
        ].contains(self)
    }
}

/// The strap's side of the conversation on `0x004B`.
enum HistoryMessage: Equatable, Sendable {
    case version(HistoryVersion)
    /// Nothing recorded at the requested time or later.
    case nothingNew
    case started(HistoryHeader)
    /// End of the data stream. The CRC-32 covers the bytes as sent, without packet indexes.
    case transferred(crc32: UInt32?)
    case acknowledged
    case failed(command: UInt8, status: HistoryStatus)
    /// Sent by the strap on its own: it has new data.
    case dataAvailable(HistoryType)

    static let replyMarker: UInt8 = 0x10
    private static let dataAvailableMarker: UInt8 = 0x11

    /// Nil for anything malformed or unknown.
    init?(_ payload: [UInt8]) {
        if payload.first == Self.dataAvailableMarker, payload.count >= 2 {
            self = .dataAvailable(HistoryType(rawValue: payload[1]))
            return
        }
        guard payload.first == Self.replyMarker, payload.count >= 3 else { return nil }
        let command = payload[1]
        let status = HistoryStatus(rawValue: payload[2])
        guard status == .success else {
            self = .failed(command: command, status: status)
            return
        }
        let data = Array(payload[3...])
        switch command {
        case 0x00:
            guard let version = HistoryVersion(data) else { return nil }
            self = .version(version)
        case 0x01:
            guard let size = try? data.u32(at: 0) else { return nil }
            if size == 0 {
                self = .nothingNew
            } else if let header = HistoryHeader(size: Int(size), data) {
                self = .started(header)
            } else {
                return nil
            }
        case 0x02:
            self = .transferred(crc32: data.count == 4 ? try? data.u32(at: 0) : nil)
        case 0x03:
            self = .acknowledged
        default:
            return nil
        }
    }
}

/// Successful START reply with data to follow.
struct HistoryHeader: Equatable, Sendable {
    /// Number of records or bytes, see `HistoryType.sizeCountsRecords`.
    let size: Int
    let firstRecordTime: HistoryTime
    let isCompressed: Bool

    /// `size u32, time (8 bytes), [compression flag, ...]`
    init?(size: Int, _ data: [UInt8]) {
        guard let time = (try? data.bytes(at: 4, count: HistoryTime.wireSize)).flatMap(HistoryTime.init(bytes:))
        else { return nil }
        self.size = size
        firstRecordTime = time
        isCompressed = data.count > 12 && data[12] == 1
    }
}

/// Reply to the version query.
public struct HistoryVersion: Equatable, Sendable {
    public let version: UInt8
    /// The types the strap can serve; nil when the list is missing or unreadable.
    public let supportedTypes: Set<HistoryType>?

    /// `version u8, flag u8, count u16, count x {type u8, flag u8}, ...`
    init?(_ data: [UInt8]) {
        guard let version = data.first else { return nil }
        self.version = version
        supportedTypes =
            if let count = try? data.u16(at: 2), let list = try? data.bytes(at: 4, count: Int(count) * 2) {
                Set(stride(from: 0, to: list.count, by: 2).map { HistoryType(rawValue: list[$0]) })
            } else {
                nil
            }
    }
}
