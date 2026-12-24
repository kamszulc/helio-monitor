import Testing

@testable import HelioProtocol

/// Repeatable random numbers (SplitMix64), so a failing case can be run again.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &self) } }
}

/// A receiver with one cipher and a fixed set of endpoints.
private struct Receiver {
    var reassembler = ChunkReassembler()
    var cipher: ChannelCipher?
    var known: (UInt16) -> Bool = { _ in true }

    mutating func accept(_ packet: [UInt8]) -> ChunkReassembler.Output {
        reassembler.accept(packet, cipher: &cipher, isKnownEndpoint: known)
    }

    mutating func messages(_ packets: [[UInt8]]) -> [ChannelMessage] { packets.compactMap { accept($0).message } }
}

private func chunks(
    endpoint: UInt16 = 1, session: UInt8 = 9, _ payload: [UInt8], mtu: Int = 20, wantsAck: Bool = true
) throws -> [[UInt8]] {
    var writer = ChunkWriter(nextSessionID: session)
    return try writer.plain(endpoint: endpoint, payload: payload, payloadMTU: mtu, wantsAck: wantsAck).chunks
}

@Suite struct ChannelVersionTests {
    @Test func parsesVersion2() throws {
        #expect(ChannelVersion.request == [1])
        #expect(try ChannelVersion(reply: [2, 2, 1]).encryptionEnabled)
        #expect(try !ChannelVersion(reply: [2, 2, 0]).encryptionEnabled)
        #expect(try ChannelVersion(reply: [2, 2, 1, 1, 1, 0]).version == 2)
    }

    @Test func rejectsEverythingElse() {
        #expect(throws: ChannelError.unsupportedVersion(1)) { try ChannelVersion(reply: [2, 1]) }
        #expect(throws: ChannelError.unsupportedVersion(3)) { try ChannelVersion(reply: [2, 3, 1]) }
        #expect(throws: ChannelError.encryptionNotReported) { try ChannelVersion(reply: [2, 2]) }
        for reply: [UInt8] in [[], [2], [4, 0, 1, 1, 0]] {
            #expect(throws: ChannelError.malformedVersionReply) { try ChannelVersion(reply: reply) }
        }
        #expect(ChannelError.unsupportedVersion(1).description.contains("version 1"))
    }
}

@Suite struct ChunksTests {
    private let key: AuthKey
    private let secret = (1...24).map { UInt8($0) }

    init() throws { key = try AuthKey(bytes: (0..<16).map { 0xA0 + $0 }) }

    private func phoneCipher() throws -> ChannelCipher { try ChannelCipher(sharedSecret: secret, authKey: key) }
    /// The strap's receive counter starts where the phone's transmit counter does.
    private func strapCipher() throws -> ChannelCipher {
        try ChannelCipher(sharedSecret: Array(secret[4..<8] + secret[0..<4] + secret[8...]), authKey: key)
    }

    // MARK: Port of ChunksTest.kt

    @Test func singleChunkMatchesSpecExample() throws {
        // docs/protocol/01 §2.4: services-list request.
        #expect(try chunks(endpoint: 0, session: 0, [3]) == [[UInt8](hex: "030700000001000000000003")])
    }

    @Test func multiChunkSplitMatchesSpecTable() throws {
        // §2.4: 52-byte payload at payload MTU 20 -> 9 + 15 + 15 + 13 bytes, flags 01 00 00 06.
        let packets = try chunks(endpoint: 0x0082, session: 7, (0..<52).map { $0 })
        #expect(packets.map(\.count) == [20, 20, 20, 18])
        #expect(packets.map { $0[1] } == [0x01, 0x00, 0x00, 0x06])
        #expect(packets.map { $0[4] } == [0, 1, 2, 3])
        #expect(packets[0][5] == 0x34)
        #expect(packets[0][9] == 0x82)
    }

    @Test func reassemblesAndAcks() throws {
        let data = (0..<40).map { UInt8($0 * 3) }
        var receiver = Receiver()
        let outputs = try chunks(endpoint: 0x0029, session: 5, data).map { receiver.accept($0) }
        #expect(outputs.count == 4)  // 9 + 15 + 15 + 1 bytes
        #expect(
            outputs.compactMap(\.message) == [
                ChannelMessage(endpoint: 0x0029, sessionID: 5, payload: data, encrypted: false)
            ])
        // Only the last chunk asked for an ACK.
        #expect(outputs.dropLast().allSatisfy { $0.ack == nil })
        #expect(try outputs.last?.ack?.packet == [UInt8](hex: "0400050103"))
    }

    @Test func lostChunkDropsTheMessageAndLaterChunksAreIgnored() throws {
        var receiver = Receiver()
        let packets = try chunks([UInt8](repeating: 0, count: 40))
        _ = receiver.accept(packets[0])
        let lost = receiver.accept(packets[2])
        #expect(lost.ack == ChannelAck(sessionID: 9, status: .packetLost, chunkIndex: 2))
        #expect(lost.dropped == .chunkLost)
        // The rest of the broken message gets no ACK and produces nothing.
        #expect(receiver.accept(packets[3]) == ChunkReassembler.Output())
        // The next message goes through.
        #expect(try receiver.messages(chunks(session: 10, [1, 2, 3])).map(\.payload) == [[1, 2, 3]])
    }

    @Test func undecryptableMessageIsAckedAndDropped() throws {
        var writer = ChunkWriter(nextSessionID: 3)
        var cipher = try phoneCipher()
        let packet = try writer.encrypted(endpoint: 1, payload: [1, 2], payloadMTU: 40, cipher: &cipher).chunks[0]
        // Before authentication, and with a cipher whose key does not match.
        let wrongKey = try ChannelCipher(sharedSecret: [UInt8](repeating: 7, count: 24), authKey: key)
        for receiverCipher in [nil, wrongKey] {
            var receiver = Receiver(cipher: receiverCipher)
            let output = receiver.accept(packet)
            #expect(output.ack?.status == .success)
            #expect(output.message == nil)
            #expect(output.dropped == .cannotDecrypt)
        }
    }

    @Test func rejectsUnknownEndpoint() throws {
        var receiver = Receiver(known: { $0 == 1 })
        let output = try receiver.accept(chunks(endpoint: 2, [1], wantsAck: false)[0])
        #expect(output.ack?.status == .unknownEndpoint)
        #expect(output.dropped == .unknownEndpoint)
        #expect(try receiver.messages(chunks(endpoint: 1, [1])).count == 1)
    }

    @Test func parsesBothAckForms() throws {
        // `04 00 session status index`, as the strap sends it (fw 3.25.0.3).
        let long = try ChannelAck(packet: [UInt8](hex: "0400010103"))
        #expect(long == ChannelAck(sessionID: 1, status: .success, chunkIndex: 3))
        let short = try ChannelAck(packet: [UInt8](hex: "04050102"))
        #expect(short == ChannelAck(sessionID: 5, status: .success, chunkIndex: 2))
        #expect(try ChannelAck(packet: [UInt8](hex: "0405010200")) == nil)  // another app id
        #expect(ChannelAck(packet: [3]) == nil)
        #expect(ChannelAck(packet: []) == nil)
        #expect(ChannelAck(packet: [3, 0, 1, 1, 0]) == nil)
        let ack = ChannelAck(sessionID: 200, status: .packetLost, chunkIndex: 255)
        #expect(ChannelAck(packet: ack.packet) == ack)
    }

    // MARK: Sender

    @Test func encryptedMessagesAlwaysAskForAnAck() throws {
        var writer = ChunkWriter()
        var cipher = try phoneCipher()
        let packets = try writer.encrypted(
            endpoint: 0x0029, payload: [UInt8](repeating: 3, count: 30), payloadMTU: 20, cipher: &cipher
        ).chunks
        #expect(packets.map { $0[1] } == [0x09, 0x08, 0x08, 0x0E])
        #expect(packets[0][5] == 30)  // the plaintext length, not the encrypted one
    }

    @Test func messageWithoutReplyHasNoAckRequest() throws {
        // The keep-alive pong: FIRST | LAST only.
        #expect(try chunks(endpoint: 0x0015, session: 0, [4], wantsAck: false)[0][1] == 0x03)
    }

    @Test func every16thChunkAsksForAnAckAndIndexesWrap() throws {
        let payload = (0..<5000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        let packets = try chunks(payload, wantsAck: false)
        #expect(packets.count > 256)
        for (position, packet) in packets.enumerated() {
            #expect(packet[4] == UInt8(truncatingIfNeeded: position))
            #expect((packet[1] & 0x04 != 0) == ((position + 1) % 16 == 0))
        }
        var receiver = Receiver()
        #expect(receiver.messages(packets).map(\.payload) == [payload])
    }

    @Test func sessionCounterWrapsAndIsKeptOnFailure() throws {
        var writer = ChunkWriter(nextSessionID: 254)
        var cipher = try phoneCipher()
        let counter = cipher.txCounter
        #expect(throws: ChannelError.payloadMTUTooSmall(11)) {
            try writer.plain(endpoint: 1, payload: [1], payloadMTU: 11)
        }
        #expect(throws: ChannelError.payloadMTUTooSmall(0)) {
            try writer.encrypted(endpoint: 1, payload: [1], payloadMTU: 0, cipher: &cipher)
        }
        #expect(cipher.txCounter == counter)
        let sessions = try (0..<3).map { _ in
            try writer.plain(endpoint: 1, payload: [1], payloadMTU: 20).sessionID
        }
        #expect(sessions == [254, 255, 0])
    }

    // MARK: Round trips

    @Test(arguments: [12, 20, 23, 182, 244, 509])
    func randomMessagesSurviveSplitAndJoin(mtu: Int) throws {
        var random = SeededGenerator(state: UInt64(mtu))
        var writer = ChunkWriter()
        var phone = try phoneCipher()
        var receiver = Receiver(cipher: try strapCipher())
        for length in Array(0...40) + (0..<40).map({ _ in Int.random(in: 41...1500, using: &random) }) {
            let payload = random.bytes(length)
            let endpoint = UInt16.random(in: 0...UInt16.max, using: &random)
            let plain = try writer.plain(endpoint: endpoint, payload: payload, payloadMTU: mtu)
            let secret = try writer.encrypted(endpoint: endpoint, payload: payload, payloadMTU: mtu, cipher: &phone)
            for (message, encrypted) in [(plain, false), (secret, true)] {
                #expect(message.chunks.allSatisfy { $0.count <= mtu })
                let expected = ChannelMessage(
                    endpoint: endpoint, sessionID: message.sessionID, payload: payload, encrypted: encrypted)
                #expect(receiver.messages(message.chunks) == [expected])
            }
        }
    }

    // MARK: Damaged streams

    @Test func repeatedChunkIsUsedOnce() throws {
        let data = (0..<40).map { UInt8($0) }
        let packets = try chunks(data)
        for position in packets.indices {
            var receiver = Receiver()
            var stream = packets
            stream.insert(packets[position], at: position)
            let outputs = stream.map { receiver.accept($0) }
            #expect(outputs.compactMap(\.message?.payload) == [data])
            #expect(outputs.allSatisfy { $0.dropped == nil })
        }
    }

    @Test func repeatedChunkIsAcknowledgedAgain() throws {
        var receiver = Receiver()
        let packets = try chunks([UInt8](repeating: 1, count: 400))
        for packet in packets[..<16] { _ = receiver.accept(packet) }
        #expect(receiver.accept(packets[15]).ack == ChannelAck(sessionID: 9, status: .success, chunkIndex: 15))
    }

    @Test func swappedChunksDropTheMessage() throws {
        let packets = try chunks([UInt8](repeating: 1, count: 60))
        for position in 0..<(packets.count - 1) {
            var receiver = Receiver()
            var stream = packets
            stream.swapAt(position, position + 1)
            #expect(receiver.messages(stream).isEmpty)
        }
    }

    @Test func chunkOfAnotherSessionDropsTheMessage() throws {
        var receiver = Receiver()
        let payload = [UInt8](repeating: 1, count: 40)
        _ = receiver.accept(try chunks(session: 1, payload)[0])
        let output = receiver.accept(try chunks(session: 2, payload)[1])
        #expect(output.ack == ChannelAck(sessionID: 2, status: .sessionMismatch, chunkIndex: 1))
        #expect(output.dropped == .sessionMismatch)
    }

    @Test func newMessageReplacesAnUnfinishedOne() throws {
        var receiver = Receiver()
        _ = receiver.accept(try chunks([UInt8](repeating: 1, count: 40))[0])
        let output = receiver.accept(try chunks(session: 10, [5])[0])
        #expect(output.message?.payload == [5])
        #expect(output.dropped == .interrupted)
    }

    @Test func wrongLengthsAreRejected() throws {
        let good = try chunks([1, 2, 3])[0]
        var receiver = Receiver()
        for packet in [good + [4], Array(good.dropLast()), Array(good[..<10])] {
            let output = receiver.accept(packet)
            #expect(output.ack?.status == .badFormat)
            #expect(output.dropped == .badFormat)
        }
        var huge = good
        huge.replaceSubrange(5..<9, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(receiver.accept(huge).dropped == .badFormat)
        huge[1] |= ChunkFlags.encrypted.rawValue
        #expect(receiver.accept(huge).dropped == .badFormat)
        // Too much data is noticed before the last chunk.
        let packets = try chunks([UInt8](repeating: 1, count: 40))
        var short = packets[0]
        short[5] = 10
        _ = receiver.accept(short)
        #expect(receiver.accept(packets[1]).dropped == .badFormat)
    }

    @Test func packetsForOthersAreIgnored() throws {
        var receiver = Receiver()
        var otherApp = try chunks([1])[0]
        otherApp[2] = 1
        for packet in [[], [3], [3, 7, 0, 0], otherApp, [4, 0, 1, 1, 0]] {
            #expect(receiver.accept(packet) == ChunkReassembler.Output())
        }
    }

    @Test func damagedStreamsNeverDeliverADamagedMessage() throws {
        var random = SeededGenerator(state: 3)
        var delivered = 0
        for _ in 0..<300 {
            var writer = ChunkWriter()
            var phone = try phoneCipher()
            var originals: [UInt8: [UInt8]] = [:]
            var stream: [[UInt8]] = []
            for number in 0..<8 {
                let payload = random.bytes(Int.random(in: 0...200, using: &random))
                let message =
                    number.isMultiple(of: 2)
                    ? try writer.plain(endpoint: 1, payload: payload, payloadMTU: 20)
                    : try writer.encrypted(endpoint: 1, payload: payload, payloadMTU: 20, cipher: &phone)
                originals[message.sessionID] = payload
                stream += message.chunks
            }
            for _ in 0..<4 {
                let position = Int.random(in: 0..<stream.count, using: &random)
                switch Int.random(in: 0..<3, using: &random) {
                case 0: stream.remove(at: position)
                case 1: stream.insert(stream[position], at: Int.random(in: 0...stream.count, using: &random))
                default: stream.swapAt(position, Int.random(in: 0..<stream.count, using: &random))
                }
            }
            var receiver = Receiver(cipher: try strapCipher())
            for message in receiver.messages(stream) {
                #expect(message.payload == originals[message.sessionID])
                delivered += 1
            }
        }
        #expect(delivered > 300)
    }

    @Test func randomPacketsNeverCrash() throws {
        var random = SeededGenerator(state: 4)
        var receiver = Receiver(cipher: try strapCipher())
        for _ in 0..<50_000 {
            var packet = random.bytes(Int.random(in: 0...40, using: &random))
            // Most packets get a plausible header so that they reach the deeper checks.
            if packet.count >= 5, Int.random(in: 0..<10, using: &random) > 0 {
                packet[0] = 3
                packet[1] &= 0x0F
                packet[2] = 0
                packet[3] &= 1
                packet[4] &= 3
            }
            if packet.count >= 11 { packet.replaceSubrange(5..<9, with: [packet[5] & 0x3F, 0, 0, 0]) }
            let output = receiver.accept(packet)
            if let message = output.message { #expect(message.payload.count <= 0x3F) }
            _ = ChannelAck(packet: packet)
            _ = try? ChannelVersion(reply: packet)
        }
    }
}
