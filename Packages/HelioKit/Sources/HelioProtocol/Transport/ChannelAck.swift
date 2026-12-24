/// Status codes of an ACK packet (unstrap docs/protocol/01 §2.3). Codes not listed there are kept as they are.
struct AckStatus: RawRepresentable, Hashable, Sendable {
    let rawValue: UInt8

    static let unknown = AckStatus(rawValue: 0)
    static let success = AckStatus(rawValue: 1)
    static let sessionMismatch = AckStatus(rawValue: 2)
    static let packetLost = AckStatus(rawValue: 3)
    static let badFormat = AckStatus(rawValue: 4)
    static let unknownEndpoint = AckStatus(rawValue: 5)
    static let receiverBusy = AckStatus(rawValue: 6)
    static let outOfMemory = AckStatus(rawValue: 7)
    static let notAuthorized = AckStatus(rawValue: 8)
    static let encryptionRequired = AckStatus(rawValue: 9)
    static let checksumMismatch = AckStatus(rawValue: 10)
    static let illegalNonce = AckStatus(rawValue: 11)
    static let cannotDecrypt = AckStatus(rawValue: 12)
}

/// An ACK packet. The phone writes its own to `0017`; the strap notifies its own on `0016`.
struct ChannelAck: Equatable, Sendable {
    static let packetType: UInt8 = 0x04

    let sessionID: UInt8
    let status: AckStatus
    let chunkIndex: UInt8

    var packet: [UInt8] { [Self.packetType, 0, sessionID, status.rawValue, chunkIndex] }

    init(sessionID: UInt8, status: AckStatus, chunkIndex: UInt8) {
        self.sessionID = sessionID
        self.status = status
        self.chunkIndex = chunkIndex
    }

    /// The strap sends `04 00 session status index` (seen on fw 3.25.0.3); the 4-byte v1 form without the
    /// app id is accepted too. Anything else, including an ACK for another app id, is nil.
    init?(packet: [UInt8]) {
        guard packet.count >= 4, packet[0] == Self.packetType else { return nil }
        if packet.count == 4 {
            self.init(sessionID: packet[1], status: AckStatus(rawValue: packet[2]), chunkIndex: packet[3])
        } else {
            guard packet[1] == 0 else { return nil }
            self.init(sessionID: packet[2], status: AckStatus(rawValue: packet[3]), chunkIndex: packet[4])
        }
    }
}
