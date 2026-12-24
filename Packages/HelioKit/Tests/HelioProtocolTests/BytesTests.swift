import Testing

@testable import HelioProtocol

@Suite struct BytesTests {
    private let data: [UInt8] = [0xFE, 0xFF, 0x01, 0x80, 0x00, 0x00, 0x00, 0x7F]

    @Test func readsLittleEndianValues() throws {
        #expect(try data.u8(at: 0) == 0xFE)
        #expect(try data.s8(at: 0) == -2)
        #expect(try data.u16(at: 2) == 0x8001)
        #expect(try data.s16(at: 0) == -2)
        #expect(try data.u32(at: 0) == 0x8001_FFFE)
        #expect(try data.u64(at: 0) == 0x7F00_0000_8001_FFFE)
    }

    @Test func readingOutsideTheDataThrows() {
        #expect(throws: ByteError.outOfRange(offset: 7, count: 2, available: 8)) { try data.u16(at: 7) }
        #expect(throws: ByteError.self) { try data.u8(at: 8) }
        #expect(throws: ByteError.self) { try data.u8(at: -1) }
        #expect(throws: ByteError.self) { try data.u32(at: .max) }
        #expect(throws: ByteError.self) { try data.bytes(at: 1, count: .max) }
        #expect(throws: ByteError.self) { try data.bytes(at: 0, count: -1) }
        #expect(throws: ByteError.self) { try [UInt8]().u8(at: 0) }
    }

    @Test func writerAndReaderRoundTrip() throws {
        var writer = ByteWriter()
        writer.u8(1)
        writer.u16(0xABCD)
        writer.u32(0xDEAD_BEEF)
        writer.u64(0x0102_0304_0506_0708)
        writer.append([0xFF, 0xFE, 0xFF, 9, 8, 7])
        #expect(writer.bytes.hex == "01cdabefbeadde0807060504030201fffeff090807")

        var reader = ByteReader(writer.bytes)
        #expect(try reader.bool())
        #expect(try reader.u16() == 0xABCD)
        #expect(try reader.u32() == 0xDEAD_BEEF)
        #expect(try reader.u64() == 0x0102_0304_0506_0708)
        #expect(try reader.s8() == -1)
        #expect(try reader.s16() == -2)
        #expect(try reader.bytes(1) == [9])
        #expect(reader.rest() == [8, 7])
        #expect(reader.remaining == 0)
    }

    @Test func failedReadKeepsPosition() throws {
        var reader = ByteReader([1, 2, 3])
        #expect(try reader.u8() == 1)
        #expect(throws: ByteError.self) { try reader.u32() }
        #expect(throws: ByteError.self) { try reader.bytes(3) }
        #expect(reader.position == 1)
        #expect(try reader.u16() == 0x0302)
    }

    @Test func parsesHex() throws {
        #expect(try [UInt8](hex: "0x04 01\n4D 00") == [4, 1, 0x4D, 0])
        #expect(try [UInt8](hex: "") == [])
        for bad in ["abc", "zz", "0x0", "+1", "１２"] {
            #expect(throws: ByteError.invalidHex) { try [UInt8](hex: bad) }
        }
    }
}
