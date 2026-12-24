/// Three-limb bit set: just enough for GF(2^163) polynomials and B-163 scalars.
struct UInt192: Equatable, Sendable {
    /// Least significant limb first.
    var low: UInt64
    var mid: UInt64
    var high: UInt64

    static let zero = UInt192(high: 0, mid: 0, low: 0)
    static let one = UInt192(high: 0, mid: 0, low: 1)

    init(high: UInt64, mid: UInt64, low: UInt64) {
        self.high = high
        self.mid = mid
        self.low = low
    }

    var isZero: Bool { low | mid | high == 0 }

    /// Position of the highest set bit plus one; 0 for zero.
    var bitLength: Int {
        if high != 0 { return 192 - high.leadingZeroBitCount }
        if mid != 0 { return 128 - mid.leadingZeroBitCount }
        return 64 - low.leadingZeroBitCount
    }

    func bit(_ index: Int) -> Bool {
        let limb = index < 64 ? low : index < 128 ? mid : high
        return (limb >> UInt64(index % 64)) & 1 == 1
    }

    static func ^ (a: UInt192, b: UInt192) -> UInt192 {
        UInt192(high: a.high ^ b.high, mid: a.mid ^ b.mid, low: a.low ^ b.low)
    }

    static func << (value: UInt192, count: Int) -> UInt192 {
        var result = value
        var left = count
        while left >= 64 {
            result = UInt192(high: result.mid, mid: result.low, low: 0)
            left -= 64
        }
        guard left > 0 else { return result }
        return UInt192(
            high: result.high << left | result.mid >> (64 - left),
            mid: result.mid << left | result.low >> (64 - left),
            low: result.low << left
        )
    }

    static func < (a: UInt192, b: UInt192) -> Bool {
        (a.high, a.mid, a.low) < (b.high, b.mid, b.low)
    }
}

extension UInt192 {
    /// Reads 24 little-endian bytes.
    init(littleEndian bytes: [UInt8]) throws(ByteError) {
        self.init(high: try bytes.u64(at: 16), mid: try bytes.u64(at: 8), low: try bytes.u64(at: 0))
    }

    var littleEndianBytes: [UInt8] {
        var writer = ByteWriter()
        writer.u64(low)
        writer.u64(mid)
        writer.u64(high)
        return writer.bytes
    }
}
