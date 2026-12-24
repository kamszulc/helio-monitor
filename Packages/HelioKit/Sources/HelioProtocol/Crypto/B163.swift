/// ECDH on NIST B-163 (sect163r2), the curve the strap uses for its auth handshake; CryptoKit lacks it.
/// Ported from unstrap's `B163.kt` (MIT).
///
/// Field GF(2^163) with f(x) = x^163 + x^7 + x^6 + x^3 + 1, curve y^2 + xy = x^3 + x^2 + b.
/// Speed does not matter: one key generation and one shared secret per connection. The arithmetic is not
/// constant time, which is fine for ephemeral keys on the owner's own device.
///
/// Wire format (unstrap docs/protocol/01 §3.2): coordinates are 24-byte little-endian, a public key is
/// X || Y (48 bytes, no prefix), the shared secret is the X coordinate (24 bytes).
enum B163 {
    static let coordinateSize = 24
    static let publicKeySize = 48

    private static let degree = 163
    private static let modulus = UInt192(high: 0x8_0000_0000, mid: 0, low: 0xC9)
    static let b = UInt192(high: 0x2_0A60_1907, mid: 0xB8C9_53CA_1481_EB10, low: 0x512F_7874_4A32_05FD)
    static let order = UInt192(high: 0x4_0000_0000, mid: 0x0000_0000_0002_92FE, low: 0x77E7_0C12_A423_4C33)
    static let generator = Point.affine(
        x: UInt192(high: 0x3_F0EB_A162, mid: 0x86A2_D57E_A099_1168, low: 0xD499_4637_E834_3E36),
        y: UInt192(high: 0x0_D51F_BC6C, mid: 0x71A0_094F_A2CD_D545, low: 0xB11C_5C0C_7973_24F1)
    )

    enum Point: Equatable, Sendable {
        case infinity
        case affine(x: UInt192, y: UInt192)
    }

    // MARK: Field arithmetic (addition is xor)

    static func multiply(_ a: UInt192, _ b: UInt192) -> UInt192 {
        var result = UInt192.zero
        var shifted = a
        for index in 0..<b.bitLength {
            if b.bit(index) { result = result ^ shifted }
            shifted = shifted << 1
            if shifted.bit(degree) { shifted = shifted ^ modulus }
        }
        return result
    }

    private static func square(_ a: UInt192) -> UInt192 { multiply(a, a) }

    /// Extended Euclidean algorithm for binary polynomials. `a` must be a non-zero field element.
    static func inverse(_ a: UInt192) -> UInt192 {
        precondition(!a.isZero, "Zero has no inverse")
        var (u, v) = (a, modulus)
        var (g1, g2) = (UInt192.one, UInt192.zero)
        while u != .one {
            var shift = u.bitLength - v.bitLength
            if shift < 0 {
                swap(&u, &v)
                swap(&g1, &g2)
                shift = -shift
            }
            u = u ^ (v << shift)
            g1 = g1 ^ (g2 << shift)
        }
        return g1.bit(degree) ? g1 ^ modulus : g1
    }

    // MARK: Curve arithmetic

    static func isOnCurve(_ point: Point) -> Bool {
        guard case .affine(let x, let y) = point else { return true }
        guard x.bitLength <= degree, y.bitLength <= degree else { return false }
        let xSquared = square(x)
        return square(y) ^ multiply(x, y) == multiply(xSquared, x) ^ xSquared ^ b
    }

    static func add(_ p: Point, _ q: Point) -> Point {
        guard case .affine(let px, let py) = p else { return q }
        guard case .affine(let qx, let qy) = q else { return p }
        if px == qx { return py == qy ? double(p) : .infinity }
        let lambda = multiply(py ^ qy, inverse(px ^ qx))
        let x = square(lambda) ^ lambda ^ px ^ qx ^ .one
        return .affine(x: x, y: multiply(lambda, px ^ x) ^ x ^ py)
    }

    static func double(_ point: Point) -> Point {
        guard case .affine(let px, let py) = point, !px.isZero else { return .infinity }
        let lambda = px ^ multiply(py, inverse(px))
        let x = square(lambda) ^ lambda ^ .one
        return .affine(x: x, y: square(px) ^ multiply(lambda ^ .one, x))
    }

    static func multiply(_ scalar: UInt192, _ point: Point) -> Point {
        var result = Point.infinity
        for index in (0..<scalar.bitLength).reversed() {
            result = double(result)
            if scalar.bit(index) { result = add(result, point) }
        }
        return result
    }

    // MARK: Encoding

    static func encode(x: UInt192, y: UInt192) -> [UInt8] { x.littleEndianBytes + y.littleEndianBytes }

    static func decodePublicKey(_ bytes: [UInt8]) throws(CryptoError) -> Point {
        guard bytes.count == publicKeySize,
            let x = try? UInt192(littleEndian: Array(bytes[..<coordinateSize])),
            let y = try? UInt192(littleEndian: Array(bytes[coordinateSize...]))
        else { throw .invalidPublicKey }
        let point = Point.affine(x: x, y: y)
        // x = 0 is the point of order two: it would give a shared secret known to anyone.
        guard !x.isZero, isOnCurve(point) else { throw .invalidPublicKey }
        return point
    }

    // MARK: ECDH

    /// An ephemeral key pair; the private scalar never shows up in descriptions or mirrors.
    struct KeyPair: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        private let scalar: UInt192
        let publicKey: [UInt8]

        init() {
            var random = SystemRandomNumberGenerator()
            self.init(using: &random)
        }

        init(using random: inout some RandomNumberGenerator) {
            while true {
                // 163 random bits; retry until the scalar is in 1..<order.
                let candidate = UInt192(high: random.next() >> 29, mid: random.next(), low: random.next())
                if let pair = try? KeyPair(scalar: candidate) {
                    self = pair
                    return
                }
            }
        }

        init(scalar: UInt192) throws(CryptoError) {
            guard !scalar.isZero, scalar < order,
                case .affine(let x, let y) = B163.multiply(scalar, generator)
            else { throw .invalidPrivateKey }
            self.scalar = scalar
            publicKey = encode(x: x, y: y)
        }

        /// X coordinate of `scalar * peer`, 24 bytes little-endian.
        func sharedSecret(with peerPublicKey: [UInt8]) throws(CryptoError) -> [UInt8] {
            let peer = try decodePublicKey(peerPublicKey)
            guard case .affine(let x, _) = B163.multiply(scalar, peer) else { throw .invalidSharedSecret }
            return x.littleEndianBytes
        }

        var description: String { "B163.KeyPair(hidden)" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: []) }
    }
}
