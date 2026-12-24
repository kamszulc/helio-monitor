import Foundation

/// SplitMix64: small, and the same on every device and system version, unlike `SystemRandomNumberGenerator`.
struct DemoRandom: RandomNumberGenerator {
    /// Each kind of value draws from its own stream, so a change to one does not reshuffle the others.
    enum Stream: UInt64 {
        case night = 1
        case stages, day, minutes, stress, temperature, hrv, breathing, oxygen, workout, live
    }

    private var state: UInt64

    init(seed: UInt64, stream: Stream, index: Int) {
        state = seed
        state = next() ^ stream.rawValue
        state = next() ^ UInt64(bitPattern: Int64(index))
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// 0..<1
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }

    /// Normally distributed around 0, never further than three `spread`s.
    mutating func noise(_ spread: Double) -> Double {
        let value = (-2 * log(1 - unit())).squareRoot() * cos(2 * .pi * unit())
        return min(3, max(-3, value)) * spread
    }

    mutating func whole(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(unit() * Double(range.count))
    }
}
