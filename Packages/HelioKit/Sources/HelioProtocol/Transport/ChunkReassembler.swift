/// A complete incoming message; `payload` is already decrypted.
struct ChannelMessage: Equatable, Sendable {
    let endpoint: UInt16
    let sessionID: UInt8
    let payload: [UInt8]
    let encrypted: Bool
}

/// Joins the strap's chunks from `0017` back into messages (unstrap docs/protocol/01 §2.2, receiver rules).
/// Ported from unstrap's `Chunks.kt` (MIT). Packets are untrusted: any error drops the whole message in
/// progress, so a delivered message is always complete. Create a new one for every connection.
struct ChunkReassembler: Sendable {
    enum DropReason: Equatable, Sendable {
        /// A new message started before the previous one was complete.
        case interrupted
        case sessionMismatch
        /// The chunk index is not the next one: a chunk was lost or arrived out of order.
        case chunkLost
        case badFormat
        case unknownEndpoint
        case cannotDecrypt
    }

    struct Output: Equatable, Sendable {
        /// To be written back to `0017`.
        var ack: ChannelAck?
        var message: ChannelMessage?
        /// Set when a message was given up on; for the log only.
        var dropped: DropReason?
    }

    private struct Partial: Sendable {
        let sessionID: UInt8
        let endpoint: UInt16
        let totalLength: Int
        var encrypted: Bool
        var body: [UInt8]
        var lastChunk: [UInt8]
        var lastIndex: UInt8

        var expectedSize: Int {
            encrypted ? ChannelCipher.encryptedSize(payloadLength: totalLength) : totalLength
        }
    }

    private var partial: Partial?

    /// Feed every `0017` notification here, in order. `cipher` is nil until the session is authenticated.
    mutating func accept(
        _ packet: [UInt8], cipher: inout ChannelCipher?, isKnownEndpoint: (UInt16) -> Bool
    ) -> Output {
        // Not a data packet, or not for this app id.
        guard packet.count >= Chunk.nextHeaderSize, packet[0] == Chunk.packetType, packet[2] == 0 else {
            return Output()
        }
        let flags = ChunkFlags(rawValue: packet[1])
        let sessionID = packet[3]
        let index = packet[4]
        let success =
            flags.contains(.needsAck) ? ChannelAck(sessionID: sessionID, status: .success, chunkIndex: index) : nil
        // Errors are reported to the strap even when the chunk did not ask for an ACK.
        func failure(_ status: AckStatus, _ reason: DropReason) -> Output {
            Output(ack: ChannelAck(sessionID: sessionID, status: status, chunkIndex: index), dropped: reason)
        }

        var output = Output(ack: success)
        var current: Partial
        if flags.contains(.first) {
            // A repeated first chunk just starts the same message again.
            if let partial, partial.lastChunk != packet { output.dropped = .interrupted }
            partial = nil
            guard let total = try? packet.u32(at: 5), let endpoint = try? packet.u16(at: 9) else {
                return failure(.badFormat, .badFormat)
            }
            guard isKnownEndpoint(endpoint) else { return failure(.unknownEndpoint, .unknownEndpoint) }
            current = Partial(
                sessionID: sessionID, endpoint: endpoint, totalLength: Int(total),
                encrypted: flags.contains(.encrypted), body: Array(packet[Chunk.firstHeaderSize...]),
                lastChunk: packet, lastIndex: index)
        } else {
            // The rest of a message whose beginning was lost or rejected: nothing to acknowledge.
            guard let started = partial else { return Output() }
            // The same chunk delivered twice: acknowledge it again, use it once.
            if started.lastChunk == packet { return output }
            partial = nil
            guard sessionID == started.sessionID else { return failure(.sessionMismatch, .sessionMismatch) }
            guard index == started.lastIndex &+ 1 else { return failure(.packetLost, .chunkLost) }
            current = started
            current.encrypted = started.encrypted || flags.contains(.encrypted)
            current.body += packet[Chunk.nextHeaderSize...]
            current.lastChunk = packet
            current.lastIndex = index
        }

        let isLast = flags.contains(.last)
        guard isLast ? current.body.count == current.expectedSize : current.body.count <= current.expectedSize else {
            return failure(.badFormat, .badFormat)
        }
        guard isLast else {
            partial = current
            return output
        }
        guard let payload = Self.payload(of: current, cipher: &cipher) else {
            // Acknowledged as received, like Zepp does: an error status only makes the strap send it again.
            output.dropped = .cannotDecrypt
            return output
        }
        output.message = ChannelMessage(
            endpoint: current.endpoint, sessionID: sessionID, payload: payload, encrypted: current.encrypted)
        return output
    }

    private static func payload(of message: Partial, cipher: inout ChannelCipher?) -> [UInt8]? {
        guard message.encrypted else { return message.body }
        return try? cipher?.decrypt(
            sessionID: message.sessionID, ciphertext: message.body, totalLength: message.totalLength)
    }
}
