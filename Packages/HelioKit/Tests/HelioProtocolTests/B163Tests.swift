import Testing

@testable import HelioProtocol

/// Port of unstrap's `B163Test.kt`. Swift has no Bouncy Castle, so the reference values come from
/// OpenSSL (`genpkey` / `pkeyutl -derive` on sect163r2, throwaway keys).
@Suite struct B163Tests {
    struct Vector: Sendable {
        let privateA, publicA, privateB, publicB, secret: String
    }

    static let vectors = [
        Vector(
            privateA: "02b0f40b5d54973e0b8de5aad9508136aa9873f7c5",
            publicA: "04018f2a5c8a60a17ee8ee8a0bccf19f960309c8f7051b020c01faa0aedbf4dc29c8964bc19bdec1ffb4",
            privateB: "00a16486706dd4dd4b2861a1e27663842a7b85d1f9",
            publicB: "01de88b3de55bc946d04e9ef2dafeb1b98b7445bf90312ab0542ca520e027daa5c5b5cecc21c11ae5215",
            secret: "009cf4d83cac4cdef6f72f833451a3e531c09c0ce9"
        ),
        Vector(
            privateA: "0336ec6212a4127aeb9aa3a5608c27096a59b0d444",
            publicA: "0711cca0f545618529dce6f39718ae0f57ef3d1ee7025d10e0c5370e81b0996bfa0ecf69f87f70ce5e9c",
            privateB: "010f672a4307a89c1a47658335ac2e5456a2637b07",
            publicB: "001c9fba362d4639c33f91addba61cb73766c009c3053b6df296dcc029e95c2d240790dd207d48868777",
            secret: "06677b481070345e4e7f1304c84b8c25433c104d24"
        ),
        Vector(
            privateA: "025bfe1533562ee7ea43138a54023f4df70b27b2d8",
            publicA: "023c6e404c03a645fc9b9ea78881b0ddfc3dd77bb200511d2e79b55bc9113105ca5f60c41b1f85e68007",
            privateB: "0021a3bac03d6d66cb0bae862045c7751f75648702",
            publicB: "04e6eab1a38c0fd1957c7e30a4faa0b4384558f1e004a8a7f4036ae04fefbc9ad8e13a2a85e4733a396d",
            secret: "05c6d4a7774545fbab2627949170ebee8f33391b9f"
        ),
    ]

    /// OpenSSL prints 21-byte big-endian numbers; the strap uses 24-byte little-endian ones.
    private func wire(_ bigEndianHex: String) throws -> [UInt8] {
        let bytes = try [UInt8](hex: bigEndianHex)
        return stride(from: 0, to: bytes.count, by: 21).flatMap { bytes[$0..<$0 + 21].reversed() + [0, 0, 0] }
    }

    private func number(_ bigEndianHex: String) throws -> UInt192 {
        try UInt192(littleEndian: wire(bigEndianHex))
    }

    @Test func curveConstantsMatchOpenSSL() throws {
        #expect(try number("020a601907b8c953ca1481eb10512f78744a3205fd") == B163.b)
        #expect(try number("040000000000000000000292fe77e70c12a4234c33") == B163.order)
        #expect(
            try B163.generator
                == .affine(
                    x: number("03f0eba16286a2d57ea0991168d4994637e8343e36"),
                    y: number("00d51fbc6c71a0094fa2cdd545b11c5c0c797324f1")
                ))
    }

    @Test func generatorIsOnCurveAndHasTheRightOrder() {
        #expect(B163.isOnCurve(B163.generator))
        #expect(B163.multiply(B163.order, B163.generator) == .infinity)
    }

    @Test func groupLawEdgeCases() throws {
        let g = B163.generator
        guard case .affine(let x, let y) = g else { return #expect(Bool(false)) }
        #expect(B163.add(g, .infinity) == g)
        #expect(B163.add(.infinity, g) == g)
        #expect(B163.add(g, .affine(x: x, y: x ^ y)) == .infinity)
        #expect(B163.add(g, g) == B163.double(g))
        #expect(B163.add(B163.double(g), g) == B163.multiply(UInt192(high: 0, mid: 0, low: 3), g))
        #expect(B163.multiply(.zero, g) == .infinity)
    }

    @Test func fieldInverse() throws {
        let a = UInt192(high: 0x1_2345_6789, mid: 0xABCD_EF01_2345_6789, low: 0xABCD_EF01_2345_6700)
        for value in [a, .one, B163.b, UInt192(high: 0x4_0000_0000, mid: 0, low: 0)] {
            #expect(B163.multiply(value, B163.inverse(value)) == .one)
        }
    }

    @Test(arguments: vectors)
    func matchesOpenSSL(vector: Vector) throws {
        let a = try B163.KeyPair(scalar: number(vector.privateA))
        let b = try B163.KeyPair(scalar: number(vector.privateB))
        #expect(try a.publicKey == wire(vector.publicA))
        #expect(try b.publicKey == wire(vector.publicB))
        #expect(try a.sharedSecret(with: b.publicKey) == wire(vector.secret))
        #expect(try b.sharedSecret(with: a.publicKey) == wire(vector.secret))
    }

    @Test func ecdhIsSymmetricAndUsesLittleEndian() throws {
        let a = B163.KeyPair()
        let b = B163.KeyPair()
        #expect(a.publicKey != b.publicKey)
        #expect(a.publicKey.count == B163.publicKeySize)
        let secret = try a.sharedSecret(with: b.publicKey)
        #expect(try b.sharedSecret(with: a.publicKey) == secret)
        #expect(secret.count == B163.coordinateSize)

        // Generator encoded little-endian: the lowest byte of Gx (0x36) comes first.
        let one = try B163.KeyPair(scalar: .one)
        #expect(one.publicKey[0] == 0x36)
        #expect(one.publicKey[23] == 0)
    }

    @Test func rejectsBadPublicKeys() throws {
        let pair = try B163.KeyPair(scalar: number(Self.vectors[0].privateA))
        let good = try wire(Self.vectors[0].publicB)
        var offCurve = good
        offCurve[0] ^= 1
        var tooWide = good
        tooWide[23] = 0x80
        // (0, sqrt(b)) is on the curve but has order two. sqrt(b) = b^(2^162).
        let root = (0..<162).reduce(B163.b) { value, _ in B163.multiply(value, value) }
        #expect(B163.isOnCurve(.affine(x: .zero, y: root)))
        let orderTwo = B163.encode(x: .zero, y: root)
        let bad = [
            [], Array(good.dropLast()), good + [0], offCurve, tooWide, orderTwo, [UInt8](repeating: 0, count: 48),
        ]
        for key in bad {
            #expect(throws: CryptoError.invalidPublicKey) { try pair.sharedSecret(with: key) }
        }
    }

    @Test func rejectsBadPrivateKeys() {
        #expect(throws: CryptoError.invalidPrivateKey) { try B163.KeyPair(scalar: .zero) }
        #expect(throws: CryptoError.invalidPrivateKey) { try B163.KeyPair(scalar: B163.order) }
    }
}
