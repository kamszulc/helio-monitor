/// Per-connection channel encryption (unstrap docs/protocol/01 §3.3, §3.6), derived from the ECDH shared
/// secret S (24 bytes) and the auth key K. Ported from unstrap's `ChannelCrypto.kt` (MIT).
struct ChannelCipher: Sendable {
    /// Counters run modulo 0xFFFFFFFF, not 2^32.
    private static let counterModulus: Int64 = 0xFFFF_FFFF
    private static let replayWindow: Int64 = 100_000
    /// Encrypted counter (u32) plus CRC-32 behind the payload.
    private static let trailerSize = 8

    let sessionKey: [UInt8]
    private(set) var txCounter: UInt32
    private(set) var rxCounter: UInt32

    init(sharedSecret: [UInt8], authKey: AuthKey) throws(CryptoError) {
        guard sharedSecret.count == B163.coordinateSize,
            let tx = try? sharedSecret.u32(at: 0), let rx = try? sharedSecret.u32(at: 4)
        else { throw .invalidSharedSecret }
        sessionKey = zip(sharedSecret[8...], authKey.bytes).map { $0 ^ $1 }
        txCounter = tx
        rxCounter = rx
    }

    /// Returns the ciphertext; the chunk header's totalLength stays `payload.count`.
    mutating func encrypt(sessionID: UInt8, payload: [UInt8]) throws(CryptoError) -> [UInt8] {
        var writer = ByteWriter()
        writer.append(payload)
        writer.u32(txCounter)
        writer.u32(CRC32.checksum(writer.bytes))
        let padding = Self.encryptedSize(payloadLength: payload.count) - writer.bytes.count
        writer.append([UInt8](repeating: 0, count: padding))
        let ciphertext = try AES128.encrypt(key: messageKey(sessionID), data: writer.bytes)
        txCounter = UInt32((Int64(txCounter) + 1) % Self.counterModulus)
        return ciphertext
    }

    /// `totalLength` is the plaintext payload length from the first chunk. A rejected message leaves
    /// the counters unchanged.
    mutating func decrypt(sessionID: UInt8, ciphertext: [UInt8], totalLength: Int) throws(CryptoError) -> [UInt8] {
        // The first check keeps the size arithmetic below from overflowing.
        guard totalLength >= 0, totalLength <= ciphertext.count,
            ciphertext.count == Self.encryptedSize(payloadLength: totalLength)
        else { throw .badEncryptedLength }
        let plain = try AES128.decrypt(key: messageKey(sessionID), data: ciphertext)
        guard let counter = try? plain.u32(at: totalLength), let checksum = try? plain.u32(at: totalLength + 4)
        else { throw .badEncryptedLength }
        guard CRC32.checksum(Array(plain[..<(totalLength + 4)])) == checksum else { throw .checksumMismatch }
        let advance = (Int64(counter) - Int64(rxCounter) + Self.counterModulus) % Self.counterModulus
        guard advance <= Self.replayWindow else { throw .counterOutsideWindow }
        rxCounter = counter
        return Array(plain[..<totalLength])
    }

    static func encryptedSize(payloadLength: Int) -> Int {
        (payloadLength + trailerSize + 15) / 16 * 16
    }

    private func messageKey(_ sessionID: UInt8) -> [UInt8] { sessionKey.map { $0 ^ sessionID } }
}

extension ChannelCipher: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "ChannelCipher(hidden)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
