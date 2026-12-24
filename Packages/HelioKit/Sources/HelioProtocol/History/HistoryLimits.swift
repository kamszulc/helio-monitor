/// What counts as a real value. Everything else is "no data".
enum HistoryLimits {
    /// As in Zepp; 254 and 255 mean "no heart rate".
    static func heartRate(_ raw: UInt8) -> Int? { (30...220).contains(raw) ? Int(raw) : nil }

    /// 80 to 100 %, as in Zepp; 127 means a failed measurement.
    static func spo2(_ raw: UInt8) -> Int? { (80...100).contains(raw) ? Int(raw) : nil }

    /// 0xFF, also sent while charging, and other values outside the scale are gaps. So is 0, probably.
    static func stress(_ raw: UInt8) -> Int? { (1...100).contains(raw) ? Int(raw) : nil }

    static func rmssd(_ raw: UInt8) -> Double? { (1...253).contains(raw) ? Double(raw) : nil }

    /// Raw unit: 0.01 ms. Up to 500 ms.
    static func sdnn(_ raw: UInt32) -> Double? { (1...50_000).contains(raw) ? Double(raw) / 100 : nil }

    static func breathRate(_ raw: UInt8) -> Int? { (4...60).contains(raw) ? Int(raw) : nil }

    /// Raw unit: 0.01 °C; 0x7FFF means no reading.
    static func skinCelsius(_ raw: Int16) -> Double? { (2000...4200).contains(raw) ? Double(raw) / 100 : nil }
    static func ambientCelsius(_ raw: Int16) -> Double? { (-4000...8500).contains(raw) ? Double(raw) / 100 : nil }

    static func pai(_ bits: UInt32) -> Double? {
        let value = Float(bitPattern: bits)
        return (0...10_000).contains(value) ? Double(value) : nil
    }

    /// For counters: a byte that was never written.
    static func written(_ raw: UInt8) -> Int? { raw == 0xFF ? nil : Int(raw) }
    static func written(_ raw: UInt16) -> Int? { raw == 0xFFFF ? nil : Int(raw) }

    /// Quarter-hours to seconds, UTC-12 to UTC+14.
    static func utcOffset(_ quarters: Int8) -> Int? { (-48...56).contains(quarters) ? Int(quarters) * 900 : nil }

    /// The strap is newer than 2020; an earlier time comes from a clock that was not set.
    static func isAfterFirstTime(_ time: Int) -> Bool { time >= 1_577_836_800 }

    /// The clocks may differ a little, but a record from a far future would move the cursor past real data.
    static let clockTolerance = 86_400

    /// A minute without data may still be filled in for this long.
    static let lateMinutes = 3600
}
