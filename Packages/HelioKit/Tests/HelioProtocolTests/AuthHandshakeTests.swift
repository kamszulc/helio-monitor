import Testing

@testable import HelioProtocol

/// Port of AuthHandshakeTest.kt. The strap's side here is written separately from `SimulatedStrap`.
@Suite struct AuthHandshakeTests {
    private let key: AuthKey
    private let otherKey: AuthKey
    private let strapKeys = B163.KeyPair()
    private let challenge = (0..<16).map { UInt8($0 * 7) }

    init() throws {
        key = try AuthKey(bytes: (0..<16).map { $0 * 0x11 })
        otherKey = try AuthKey(bytes: (0..<16).map { 0xFF - $0 * 0x11 })
    }

    private var exchangeReply: [UInt8] { [0x10, 4, 1] + challenge + strapKeys.publicKey }

    @Test func handshakeAgreesOnSessionKey() throws {
        let handshake = AuthHandshake(authKey: key)
        let request = handshake.keyExchangeRequest
        #expect(request.count == 52)
        #expect(Array(request[..<4]) == [4, 2, 0, 2])
        let strapCipher = try ChannelCipher(
            sharedSecret: strapKeys.sharedSecret(with: Array(request[4...])), authKey: key)

        let proof = try handshake.proof(for: exchangeReply)
        let expected =
            try [5] + AES128.encrypt(key: key.bytes, data: challenge)
            + AES128.encrypt(key: strapCipher.sessionKey, data: challenge)
        #expect(proof.request == expected)
        #expect(proof.request.count == 33)
        #expect(proof.cipher.sessionKey == strapCipher.sessionKey)
        #expect(throws: Never.self) { try AuthHandshake.verify([0x10, 5, 1]) }
    }

    @Test func aWrongKeyGivesAnotherProof() throws {
        let right = AuthHandshake(authKey: key, keys: strapKeys)
        let wrong = AuthHandshake(authKey: otherKey, keys: strapKeys)
        #expect(try right.proof(for: exchangeReply).request != wrong.proof(for: exchangeReply).request)
    }

    @Test func wrongKeyIsReportedApartFromOtherErrors() {
        #expect(throws: StrapError.wrongKey(.keyMismatch)) { try AuthHandshake.verify([0x10, 5, 0x26]) }
        #expect(throws: StrapError.wrongKey(.keyNotFound)) {
            try AuthHandshake(authKey: key).proof(for: [0x10, 4, 0x07])
        }
        #expect(StrapError.wrongKey(.keyMismatch).description.contains("wrong auth key"))
        for status: UInt8 in [0, 2, 3, 4, 5, 6, 8, 9, 0x20, 0x25, 0x41, 0x81, 0xEE] {
            #expect(throws: StrapError.authenticationFailed(AuthStatus(rawValue: status))) {
                try AuthHandshake.verify([0x10, 5, status])
            }
        }
        #expect(AuthStatus(rawValue: 0xEE).description == "status 0xee")
    }

    @Test func recognizesOnlyTheRealReplyPrefix() {
        #expect(AuthHandshake.isReply([0x10, 4, 1, 9], to: 4))
        #expect(!AuthHandshake.isReply([5, 1, 9], to: 4))
        #expect(!AuthHandshake.isReply([0x10, 5, 1], to: 4))
        #expect(!AuthHandshake.isReply([0x10, 4], to: 4))
    }

    @Test func malformedKeyExchangeRepliesAreRejected() {
        let handshake = AuthHandshake(authKey: key)
        let notOnCurve = [0x10, 4, 1] + challenge + [UInt8](repeating: 1, count: 48)
        for reply in [[], [0x10, 4, 1], Array(exchangeReply.dropLast()), notOnCurve] {
            #expect(throws: StrapError.malformedReply(endpoint: 0x0082)) { try handshake.proof(for: reply) }
        }
    }
}
