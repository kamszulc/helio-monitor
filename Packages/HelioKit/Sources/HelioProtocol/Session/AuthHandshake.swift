/// Status byte of the strap's authentication replies (unstrap docs/protocol/01 §3.4).
public struct AuthStatus: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let success = AuthStatus(rawValue: 0x01)
    /// The strap has no key: it was unbound.
    public static let keyNotFound = AuthStatus(rawValue: 0x07)
    /// The strap has another key.
    public static let keyMismatch = AuthStatus(rawValue: 0x26)

    var error: StrapError {
        self == .keyNotFound || self == .keyMismatch ? .wrongKey(self) : .authenticationFailed(self)
    }
}

extension AuthStatus: CustomStringConvertible {
    public var description: String {
        switch rawValue {
        case 0x00: "other error"
        case 0x01: "success"
        case 0x02: "invalid state"
        case 0x03: "unknown command"
        case 0x04: "operation failed"
        case 0x05: "a workout is in progress"
        case 0x06: "invalid parameter"
        case 0x07: "no key on the strap (it was unbound)"
        case 0x08: "signature verification failed"
        case 0x09: "API level insufficient"
        case 0x20: "cannot save key"
        case 0x21: "rejected on the strap"
        case 0x22: "public key hash failed"
        case 0x23: "AES failed"
        case 0x24: "out of memory"
        case 0x25: "binding ciphertext mismatch"
        case 0x26: "wrong auth key"
        case 0x27: "ECDH private key failed"
        case 0x28: "ECDH shared secret failed"
        case 0x41: "binding protection is on"
        case 0x81: "local binding forbidden"
        default: "status 0x\([rawValue].hex)"
        }
    }
}

/// Authentication with a key the strap already knows, on endpoint `0x0082`. Ported from unstrap's `Auth.kt`
/// (MIT). Does no I/O: send `keyExchangeRequest`, pass the reply to `proof(for:)`, send the proof, check the
/// last reply with `verify(_:)`. Use a new one for every connection.
struct AuthHandshake: Sendable {
    /// The meaning of the three bytes after the command is unknown; Zepp always sends them.
    static let keyExchangePrefix: [UInt8] = [keyExchangeCommand, 0x02, 0x00, 0x02]
    static let keyExchangeCommand: UInt8 = 0x04
    static let proofCommand: UInt8 = 0x05
    private static let replyMarker: UInt8 = 0x10
    private static let challengeSize = 16

    private let authKey: AuthKey
    private let keys: B163.KeyPair

    init(authKey: AuthKey, keys: B163.KeyPair = B163.KeyPair()) {
        self.authKey = authKey
        self.keys = keys
    }

    var keyExchangeRequest: [UInt8] { Self.keyExchangePrefix + keys.publicKey }

    /// Whether a message on the auth endpoint answers `command`: `10 command status ...`.
    static func isReply(_ payload: [UInt8], to command: UInt8) -> Bool {
        payload.count >= 3 && payload[0] == replyMarker && payload[1] == command
    }

    /// `reply` is `10 04 status challenge[16] publicKey[48]`. The cipher is valid once the strap accepts the proof.
    func proof(for reply: [UInt8]) throws -> (request: [UInt8], cipher: ChannelCipher) {
        try Self.checkStatus(reply, of: Self.keyExchangeCommand)
        guard let challenge = try? reply.bytes(at: 3, count: Self.challengeSize),
            let strapKey = try? reply.bytes(at: 3 + Self.challengeSize, count: B163.publicKeySize),
            let secret = try? keys.sharedSecret(with: strapKey)
        else { throw StrapError.malformedReply(endpoint: Endpoint.authentication) }
        let cipher = try ChannelCipher(sharedSecret: secret, authKey: authKey)
        let request =
            try [Self.proofCommand] + AES128.encrypt(key: authKey.bytes, data: challenge)
            + AES128.encrypt(key: cipher.sessionKey, data: challenge)
        return (request, cipher)
    }

    /// `reply` is `10 05 status`.
    static func verify(_ reply: [UInt8]) throws(StrapError) { try checkStatus(reply, of: proofCommand) }

    private static func checkStatus(_ reply: [UInt8], of command: UInt8) throws(StrapError) {
        guard isReply(reply, to: command) else { throw .malformedReply(endpoint: Endpoint.authentication) }
        let status = AuthStatus(rawValue: reply[2])
        guard status == .success else { throw status.error }
    }
}
