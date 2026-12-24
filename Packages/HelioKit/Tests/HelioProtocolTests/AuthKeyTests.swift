import Testing

@testable import HelioProtocol

@Suite struct AuthKeyTests {
    private static let hex = "3c4a6f0e9b1d22e7a8c5f01b6d9e4a77"  // synthetic key from unstrap's tests

    @Test(arguments: [
        hex, hex.uppercased(), "0x" + hex, "0X" + hex.uppercased(), " 0x" + hex + "\n",
        "3c4a 6f0e 9b1d 22e7 a8c5 f01b 6d9e 4a77",
    ])
    func acceptsUsualSpellings(text: String) throws {
        #expect(try AuthKey(hex: text).bytes.hex == Self.hex)
    }

    @Test func rejectsWrongInput() {
        #expect(throws: AuthKey.ParseError.wrongLength) { try AuthKey(hex: "") }
        #expect(throws: AuthKey.ParseError.wrongLength) { try AuthKey(hex: String(Self.hex.dropLast(2))) }
        #expect(throws: AuthKey.ParseError.wrongLength) { try AuthKey(hex: Self.hex + "00") }
        #expect(throws: AuthKey.ParseError.notHex) { try AuthKey(hex: String(Self.hex.dropLast())) }
        #expect(throws: AuthKey.ParseError.notHex) { try AuthKey(hex: String(Self.hex.dropLast()) + "g") }
        #expect(throws: AuthKey.ParseError.wrongLength) { try AuthKey(bytes: [1, 2, 3]) }
    }

    @Test func neverPrintsTheKey() throws {
        let key = try AuthKey(hex: Self.hex)
        var dumped = ""
        dump(key, to: &dumped)
        dump([key], to: &dumped)
        let texts = ["\(key)", String(describing: key), String(reflecting: key), "\(Optional(key) as Any)", dumped]
        for text in texts {
            #expect(!text.lowercased().contains("3c4a"))
            #expect(!text.contains("60"))  // first byte in decimal, as an array would print it
        }
        #expect(Mirror(reflecting: key).children.isEmpty)
    }
}
