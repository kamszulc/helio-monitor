import Testing

@testable import HelioProtocol

@Suite struct ChannelCryptoTests {
    private let key: AuthKey
    private let challenge = (0..<16).map { UInt8($0 * 5 + 1) }
    /// txCounter 0x04030201, rxCounter 0x08070605.
    private let secret = (1...24).map { UInt8($0) }

    init() throws {
        key = try AuthKey(hex: "3c4a6f0e9b1d22e7a8c5f01b6d9e4a77")
    }

    /// The strap's view of the same session: its tx counter is the phone's rx counter and vice versa.
    private func deviceCipher(secret: [UInt8]) throws -> ChannelCipher {
        try ChannelCipher(sharedSecret: Array(secret[4..<8] + secret[0..<4] + secret[8...]), authKey: key)
    }

    // MARK: Standard vectors

    @Test func aesMatchesStandardVectors() throws {
        // FIPS-197 appendix C.1.
        let fipsKey = try [UInt8](hex: "000102030405060708090a0b0c0d0e0f")
        let fipsPlain = try [UInt8](hex: "00112233445566778899aabbccddeeff")
        let fipsCipher = try [UInt8](hex: "69c4e0d86a7b0430d8cdb78070b4c55a")
        #expect(try AES128.encrypt(key: fipsKey, data: fipsPlain) == fipsCipher)
        #expect(try AES128.decrypt(key: fipsKey, data: fipsCipher) == fipsPlain)
        // NIST SP 800-38A F.1.1, two blocks.
        let ecbKey = try [UInt8](hex: "2b7e151628aed2a6abf7158809cf4f3c")
        let ecbPlain = try [UInt8](hex: "6bc1bee22e409f96e93d7e117393172a ae2d8a571e03ac9c9eb76fac45af8e51")
        let ecbCipher = try [UInt8](hex: "3ad77bb40d7a3660a89ecaf32466ef97 f5d3d58503b9699de785895a96fdbaaf")
        #expect(try AES128.encrypt(key: ecbKey, data: ecbPlain) == ecbCipher)
        #expect(try AES128.decrypt(key: ecbKey, data: ecbCipher) == ecbPlain)
    }

    @Test func aesRejectsBadLengths() {
        let block = [UInt8](repeating: 0, count: 16)
        #expect(throws: CryptoError.invalidKeyLength) { try AES128.encrypt(key: [1, 2], data: block) }
        #expect(throws: CryptoError.invalidKeyLength) { try AES128.encrypt(key: block + block, data: block) }
        #expect(throws: CryptoError.notBlockAligned) { try AES128.decrypt(key: block, data: [1, 2, 3]) }
    }

    @Test func crcMatchesStandardVectors() {
        #expect(CRC32.checksum(Array("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Array("The quick brown fox jumps over the lazy dog".utf8)) == 0x414F_A339)
        #expect(CRC32.checksum([]) == 0)
    }

    // MARK: Handshake proofs, the crypto part of `ChannelSessionTest.kt`

    @Test func bothSidesDeriveTheSameSessionAndExchangeMessages() throws {
        let phoneKeys = B163.KeyPair()
        let strapKeys = B163.KeyPair()
        let phoneSecret = try phoneKeys.sharedSecret(with: strapKeys.publicKey)
        var phone = try ChannelCipher(sharedSecret: phoneSecret, authKey: key)
        var strap = try deviceCipher(secret: strapKeys.sharedSecret(with: phoneKeys.publicKey))
        #expect(
            try AES128.encrypt(key: phone.sessionKey, data: challenge)
                == AES128.encrypt(key: strap.sessionKey, data: challenge))

        for sessionID in [UInt8(0), 7, 255] {
            let request = try phone.encrypt(sessionID: sessionID, payload: [3])
            #expect(try strap.decrypt(sessionID: sessionID, ciphertext: request, totalLength: 1) == [3])
            let reply = try strap.encrypt(sessionID: sessionID, payload: [4, 1, 0x4D, 0])
            #expect(try phone.decrypt(sessionID: sessionID, ciphertext: reply, totalLength: 4) == [4, 1, 0x4D, 0])
        }
    }

    @Test func wrongKeyGivesDifferentProofsAndUnreadableMessages() throws {
        let wrong = try AuthKey(bytes: [UInt8](repeating: 0, count: 16))
        var phone = try ChannelCipher(sharedSecret: secret, authKey: wrong)
        var strap = try deviceCipher(secret: secret)
        #expect(phone.sessionKey != strap.sessionKey)
        #expect(
            try AES128.encrypt(key: wrong.bytes, data: challenge) != AES128.encrypt(key: key.bytes, data: challenge))
        let message = try phone.encrypt(sessionID: 1, payload: [3])
        #expect(throws: CryptoError.checksumMismatch) {
            try strap.decrypt(sessionID: 1, ciphertext: message, totalLength: 1)
        }
    }

    // MARK: Message format

    @Test func derivesKeyAndCountersFromTheSecret() throws {
        let cipher = try ChannelCipher(sharedSecret: secret, authKey: key)
        #expect(cipher.txCounter == 0x0403_0201)
        #expect(cipher.rxCounter == 0x0807_0605)
        #expect(cipher.sessionKey[0] == 9 ^ 0x3C)
        #expect(cipher.sessionKey[15] == 24 ^ 0x77)
        #expect(!"\(cipher)".contains("sessionKey"))
        #expect(throws: CryptoError.invalidSharedSecret) {
            try ChannelCipher(sharedSecret: Array(secret.dropLast()), authKey: key)
        }
    }

    @Test func plaintextLayoutFollowsTheProtocol() throws {
        var cipher = try ChannelCipher(sharedSecret: secret, authKey: key)
        let message = try cipher.encrypt(sessionID: 0x5A, payload: [0xAA, 0xBB])
        let plain = try AES128.decrypt(key: cipher.sessionKey.map { $0 ^ 0x5A }, data: message)
        #expect(Array(plain[..<6]) == [0xAA, 0xBB, 1, 2, 3, 4])
        #expect(try plain.u32(at: 6) == CRC32.checksum(Array(plain[..<6])))
        #expect(plain[10...].allSatisfy { $0 == 0 })
        #expect(cipher.txCounter == 0x0403_0202)
    }

    @Test(arguments: [0, 1, 7, 8, 9, 24, 500])
    func roundTripsEveryPaddingLength(count: Int) throws {
        var phone = try ChannelCipher(sharedSecret: secret, authKey: key)
        var strap = try deviceCipher(secret: secret)
        let payload = (0..<count).map { UInt8(truncatingIfNeeded: $0) }
        let message = try phone.encrypt(sessionID: 9, payload: payload)
        #expect(message.count == ChannelCipher.encryptedSize(payloadLength: count))
        #expect(try strap.decrypt(sessionID: 9, ciphertext: message, totalLength: count) == payload)
    }

    @Test func rejectsDamagedAndTooShortMessages() throws {
        var phone = try ChannelCipher(sharedSecret: secret, authKey: key)
        var strap = try deviceCipher(secret: secret)
        let message = try phone.encrypt(sessionID: 1, payload: [1, 2, 3])
        for length in [-1, 9, 100, Int.max] {
            #expect(throws: CryptoError.badEncryptedLength) {
                try strap.decrypt(sessionID: 1, ciphertext: message, totalLength: length)
            }
        }
        for short in [[], Array(message.dropLast())] {
            #expect(throws: CryptoError.badEncryptedLength) {
                try strap.decrypt(sessionID: 1, ciphertext: short, totalLength: 3)
            }
        }
        var damaged = message
        damaged[0] ^= 1
        #expect(throws: CryptoError.checksumMismatch) {
            try strap.decrypt(sessionID: 1, ciphertext: damaged, totalLength: 3)
        }
        #expect(throws: CryptoError.checksumMismatch) {
            try strap.decrypt(sessionID: 2, ciphertext: message, totalLength: 3)
        }
        // Rejected messages do not move the counter, so the good one still gets through.
        #expect(try strap.decrypt(sessionID: 1, ciphertext: message, totalLength: 3) == [1, 2, 3])
    }

    @Test func rejectsOldAndFarAheadCounters() throws {
        func message(counter: UInt32) throws -> [UInt8] {
            var writer = ByteWriter()
            writer.u32(counter)
            writer.append([0, 0, 0, 0] + secret[8...])
            var sender = try ChannelCipher(sharedSecret: writer.bytes, authKey: key)
            return try sender.encrypt(sessionID: 1, payload: [1])
        }
        var phone = try ChannelCipher(sharedSecret: secret, authKey: key)
        let start = phone.rxCounter
        for bad in [start - 1, start + 100_001] {
            #expect(throws: CryptoError.counterOutsideWindow) {
                try phone.decrypt(sessionID: 1, ciphertext: message(counter: bad), totalLength: 1)
            }
        }
        #expect(phone.rxCounter == start)
        #expect(try phone.decrypt(sessionID: 1, ciphertext: message(counter: start + 100_000), totalLength: 1) == [1])
        #expect(phone.rxCounter == start + 100_000)
    }

    @Test func countersWrapAtFFFFFFFF() throws {
        let edge: [UInt8] = [0xFE, 0xFF, 0xFF, 0xFF, 0xFE, 0xFF, 0xFF, 0xFF] + secret[8...]
        var phone = try ChannelCipher(sharedSecret: edge, authKey: key)
        var strap = try deviceCipher(secret: edge)
        for expected in [UInt32(0), 1] {
            let message = try phone.encrypt(sessionID: 1, payload: [1])
            #expect(phone.txCounter == expected)
            #expect(try strap.decrypt(sessionID: 1, ciphertext: message, totalLength: 1) == [1])
        }
        #expect(strap.rxCounter == 0)
    }
}
