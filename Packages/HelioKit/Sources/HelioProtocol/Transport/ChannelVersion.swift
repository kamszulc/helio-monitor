/// Why the channel could not be used or a message could not be framed.
public enum ChannelError: Error, Equatable, Sendable {
    /// The reply to the version query is too short or has the wrong marker.
    case malformedVersionReply
    /// Only v2 framing is implemented; the value is what the strap reported.
    case unsupportedVersion(UInt8)
    /// The strap does not report the encrypted channel, so the ECDH authentication cannot work.
    case encryptionNotReported
    /// The link's payload MTU leaves no room for data behind the chunk header.
    case payloadMTUTooSmall(Int)
    case messageTooLong
}

extension ChannelError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .malformedVersionReply: "The strap's reply to the channel version query is malformed"
        case .unsupportedVersion(let version): "Unsupported channel version \(version), only version 2 is supported"
        case .encryptionNotReported: "The strap does not report support for the encrypted channel"
        case .payloadMTUTooSmall(let mtu): "Payload MTU \(mtu) is too small for a channel chunk"
        case .messageTooLong: "The message is too long for the channel"
        }
    }
}

/// The strap's reply to the channel version query (unstrap docs/protocol/01 §2.1).
public struct ChannelVersion: Equatable, Sendable {
    public static let supported: UInt8 = 2
    /// Written to `0016`; the reply is notified on `0016`.
    static let request: [UInt8] = [0x01]
    private static let replyMarker: UInt8 = 0x02

    public let version: UInt8
    public let encryptionEnabled: Bool

    /// Whether a `0016` notification is a version reply (and not, for example, an ACK).
    static func isReply(_ packet: [UInt8]) -> Bool { packet.first == replyMarker }

    init(reply: [UInt8]) throws(ChannelError) {
        guard Self.isReply(reply), reply.count >= 2 else { throw .malformedVersionReply }
        guard reply[1] == Self.supported else { throw .unsupportedVersion(reply[1]) }
        guard reply.count >= 3 else { throw .encryptionNotReported }
        version = reply[1]
        encryptionEnabled = reply[2] != 0
    }
}
