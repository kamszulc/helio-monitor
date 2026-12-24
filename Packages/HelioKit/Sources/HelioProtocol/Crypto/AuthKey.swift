/// The strap's 16-byte auth key. It is a secret: printing, interpolating, dumping or mirroring the value
/// never reveals it, and parse errors never repeat the input.
public struct AuthKey: Sendable, Equatable {
    public static let byteCount = 16

    public enum ParseError: Error, Equatable {
        /// Something other than hex digits, whitespace and an optional `0x` prefix, or an odd digit count.
        case notHex
        case wrongLength
    }

    /// Raw key material, only for the Keychain and the handshake.
    public let bytes: [UInt8]

    public init(bytes: [UInt8]) throws(ParseError) {
        guard bytes.count == Self.byteCount else { throw .wrongLength }
        self.bytes = bytes
    }

    /// Accepts 32 hex digits in either case, with optional `0x` and whitespace.
    public init(hex: String) throws(ParseError) {
        guard let bytes = try? [UInt8](hex: hex) else { throw .notHex }
        try self.init(bytes: bytes)
    }
}

extension AuthKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "AuthKey(hidden)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
