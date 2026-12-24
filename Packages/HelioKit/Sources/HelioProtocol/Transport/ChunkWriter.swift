/// v2 data chunk layout (unstrap docs/protocol/01 §2.2). Ported from unstrap's `Chunks.kt` (MIT).
enum Chunk {
    static let packetType: UInt8 = 0x03
    /// type, flags, app id, session, index, total length (u32), endpoint (u16)
    static let firstHeaderSize = 11
    /// type, flags, app id, session, index
    static let nextHeaderSize = 5
}

struct ChunkFlags: OptionSet, Sendable {
    let rawValue: UInt8

    static let first = ChunkFlags(rawValue: 0x01)
    static let last = ChunkFlags(rawValue: 0x02)
    static let needsAck = ChunkFlags(rawValue: 0x04)
    static let encrypted = ChunkFlags(rawValue: 0x08)
}

/// One logical message split into packets for `0016`, to be written in order.
struct OutgoingMessage: Equatable, Sendable {
    /// The strap's ACKs for this message carry the same session id.
    let sessionID: UInt8
    let chunks: [[UInt8]]
}

/// Splits messages into chunks and numbers them: every logical message takes the next session id (mod 256).
/// A message that fails to build uses up neither a session id nor a cipher counter.
struct ChunkWriter: Sendable {
    /// Every 16th chunk of a long message asks for an ACK.
    private static let ackInterval = 16

    private(set) var nextSessionID: UInt8

    init(nextSessionID: UInt8 = 0) { self.nextSessionID = nextSessionID }

    /// `payloadMTU` is ATT MTU - 3. `wantsAck` false leaves the ACK request off the last chunk, for messages
    /// the strap does not acknowledge.
    mutating func plain(
        endpoint: UInt16, payload: [UInt8], payloadMTU: Int, wantsAck: Bool = true
    ) throws(ChannelError) -> OutgoingMessage {
        let total = try Self.totalLength(payload, payloadMTU: payloadMTU)
        return split(
            body: payload, totalLength: total, endpoint: endpoint, payloadMTU: payloadMTU,
            lastFlags: wantsAck ? [.last, .needsAck] : .last, commonFlags: [])
    }

    /// Encrypted messages always ask for an ACK, as Zepp's do.
    mutating func encrypted(
        endpoint: UInt16, payload: [UInt8], payloadMTU: Int, cipher: inout ChannelCipher
    ) throws -> OutgoingMessage {
        let total = try Self.totalLength(payload, payloadMTU: payloadMTU)
        let body = try cipher.encrypt(sessionID: nextSessionID, payload: payload)
        return split(
            body: body, totalLength: total, endpoint: endpoint, payloadMTU: payloadMTU,
            lastFlags: [.last, .needsAck], commonFlags: .encrypted)
    }

    private static func totalLength(_ payload: [UInt8], payloadMTU: Int) throws(ChannelError) -> UInt32 {
        guard payloadMTU > Chunk.firstHeaderSize else { throw .payloadMTUTooSmall(payloadMTU) }
        guard let total = UInt32(exactly: payload.count) else { throw .messageTooLong }
        return total
    }

    /// `totalLength` is the plaintext size also when `body` is encrypted.
    private mutating func split(
        body: [UInt8], totalLength: UInt32, endpoint: UInt16, payloadMTU: Int,
        lastFlags: ChunkFlags, commonFlags: ChunkFlags
    ) -> OutgoingMessage {
        let sessionID = nextSessionID
        nextSessionID &+= 1
        var chunks: [[UInt8]] = []
        var offset = 0
        repeat {
            let isFirst = chunks.isEmpty
            let room = payloadMTU - (isFirst ? Chunk.firstHeaderSize : Chunk.nextHeaderSize)
            let end = min(offset + room, body.count)
            var flags = commonFlags
            if isFirst { flags.insert(.first) }
            if end == body.count { flags.formUnion(lastFlags) }
            if (chunks.count + 1).isMultiple(of: Self.ackInterval) { flags.insert(.needsAck) }
            var writer = ByteWriter()
            writer.u8(Chunk.packetType)
            writer.u8(flags.rawValue)
            writer.u8(0)
            writer.u8(sessionID)
            writer.u8(UInt8(truncatingIfNeeded: chunks.count))
            if isFirst {
                writer.u32(totalLength)
                writer.u16(endpoint)
            }
            writer.append(Array(body[offset..<end]))
            chunks.append(writer.bytes)
            offset = end
        } while offset < body.count
        return OutgoingMessage(sessionID: sessionID, chunks: chunks)
    }
}
