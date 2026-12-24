enum Statistics {
    static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Averages per clock minute, keyed by minutes since 1970.
    static func minuteAverages(_ samples: [Sample]) -> [Int: Double] {
        Dictionary(grouping: samples) { $0.time / 60 }.compactMapValues { mean($0.map(\.value)) }
    }
}

extension Sample {
    /// Whether the value can be a heart rate at all, in beats per minute.
    var isHeartRate: Bool { (30.0...220.0).contains(value) }
}
