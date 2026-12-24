/// Little-endian helpers; the strap's wire format is little-endian throughout.
/// Data from the radio is untrusted, so every read checks its range and throws instead of trapping.

public enum ByteError: Error, Equatable {
    case outOfRange(offset: Int, count: Int, available: Int)
    case invalidHex
}

extension Array where Element == UInt8 {
    public func u8(at offset: Int) throws(ByteError) -> UInt8 { try littleEndian(at: offset) }
    public func s8(at offset: Int) throws(ByteError) -> Int8 { try littleEndian(at: offset) }
    public func u16(at offset: Int) throws(ByteError) -> UInt16 { try littleEndian(at: offset) }
    public func s16(at offset: Int) throws(ByteError) -> Int16 { try littleEndian(at: offset) }
    public func u32(at offset: Int) throws(ByteError) -> UInt32 { try littleEndian(at: offset) }
    public func u64(at offset: Int) throws(ByteError) -> UInt64 { try littleEndian(at: offset) }

    /// A copy of `count` bytes starting at `offset`.
    public func bytes(at offset: Int, count: Int) throws(ByteError) -> [UInt8] {
        guard offset >= 0, count >= 0, offset <= self.count, count <= self.count - offset else {
            throw .outOfRange(offset: offset, count: count, available: self.count)
        }
        return Array(self[offset..<offset + count])
    }

    private func littleEndian<T: FixedWidthInteger>(at offset: Int) throws(ByteError) -> T {
        let raw = try bytes(at: offset, count: T.bitWidth / 8)
        return raw.reversed().reduce(T.zero) { ($0 << 8) | T(truncatingIfNeeded: $1) }
    }

    /// Lowercase hex without separators. Never use it on key material that may reach a log.
    public var hex: String {
        let digits = [Character]("0123456789abcdef")
        return String(flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0xF)]] })
    }

    /// Parses hex in either case, with an optional `0x` prefix; whitespace is ignored.
    public init(hex text: String) throws(ByteError) {
        var digits = text.filter { !$0.isWhitespace }.utf8[...]
        if digits.starts(with: "0x".utf8) || digits.starts(with: "0X".utf8) { digits = digits.dropFirst(2) }
        guard digits.count.isMultiple(of: 2) else { throw .invalidHex }
        self = []
        reserveCapacity(digits.count / 2)
        var high: UInt8?
        for digit in digits {
            let value: UInt8
            switch digit {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = digit - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): value = digit - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): value = digit - UInt8(ascii: "A") + 10
            default: throw .invalidHex
            }
            if let upper = high {
                append(upper << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
    }
}

/// Sequential little-endian reader. A failed read leaves the position unchanged.
public struct ByteReader: Sendable {
    private let data: [UInt8]
    public private(set) var position = 0

    public init(_ data: [UInt8]) { self.data = data }

    public var remaining: Int { data.count - position }

    public mutating func u8() throws(ByteError) -> UInt8 { try next(data.u8(at: position)) }
    public mutating func s8() throws(ByteError) -> Int8 { try next(data.s8(at: position)) }
    public mutating func u16() throws(ByteError) -> UInt16 { try next(data.u16(at: position)) }
    public mutating func s16() throws(ByteError) -> Int16 { try next(data.s16(at: position)) }
    public mutating func u32() throws(ByteError) -> UInt32 { try next(data.u32(at: position)) }
    public mutating func u64() throws(ByteError) -> UInt64 { try next(data.u64(at: position)) }
    public mutating func bool() throws(ByteError) -> Bool { try u8() != 0 }

    public mutating func bytes(_ count: Int) throws(ByteError) -> [UInt8] {
        let result = try data.bytes(at: position, count: count)
        position += count
        return result
    }

    public mutating func rest() -> [UInt8] {
        defer { position = data.count }
        return Array(data[position...])
    }

    private mutating func next<T: FixedWidthInteger>(_ value: T) -> T {
        position += T.bitWidth / 8
        return value
    }
}

/// Growable buffer for building little-endian payloads. Integer width is fixed by the argument type,
/// so a value that does not fit is caught where it is converted.
public struct ByteWriter: Sendable {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    public mutating func u8(_ value: UInt8) { bytes.append(value) }
    public mutating func u16(_ value: UInt16) { append(value) }
    public mutating func u32(_ value: UInt32) { append(value) }
    public mutating func u64(_ value: UInt64) { append(value) }
    public mutating func append(_ data: [UInt8]) { bytes += data }

    private mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }
}
