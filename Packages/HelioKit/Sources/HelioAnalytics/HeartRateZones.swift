/// Five zones by share of the maximum heart rate (unstrap `calculations.md` §13).
public enum HeartRateZone: Int, CaseIterable, Sendable {
    case one = 1
    case two, three, four, five

    /// Percent of the maximum. The limit itself belongs to the zone.
    public var lowerPercent: Int { 40 + 10 * rawValue }

    /// The lowest whole heart rate in the zone. The zone ends just below the next one; the last has no end.
    public func lowerLimit(maximum: MaximumHeartRate) -> Int {
        (lowerPercent * maximum.value + 99) / 100
    }

    /// Nil below the first zone.
    public init?(heartRate: Double, maximum: MaximumHeartRate) {
        let zone = Self.allCases.last { heartRate * 100 >= Double($0.lowerPercent * maximum.value) }
        guard let zone else { return nil }
        self = zone
    }
}

/// Counts time in zones one reading at a time, so a live workout and a stored one give the same numbers.
public struct ZoneTimes: Equatable, Sendable {
    /// A reading stands for the time until the next one, but never longer than this. The rest is a gap.
    public static let longestGap = 5

    public let maximum: MaximumHeartRate
    public private(set) var secondsBelowZones = 0
    private var zones: [HeartRateZone: Int] = [:]
    private var last: Sample?

    public init(maximum: MaximumHeartRate) {
        self.maximum = maximum
    }

    /// A stored workout, without its pauses and anything recorded after its end.
    public init(_ workout: WorkoutInput, maximum: MaximumHeartRate) {
        self.init(maximum: maximum)
        for sample in workout.heartRate.sorted(by: { $0.time < $1.time }) where workout.isActive(at: sample.time) {
            if let last, workout.pauses.contains(where: { $0.lowerBound < sample.time && $0.upperBound > last.time }) {
                interrupt()
            }
            add(sample)
        }
    }

    public func seconds(in zone: HeartRateZone) -> Int { zones[zone] ?? 0 }

    /// Time with a known heart rate, in and below the zones. What is missing from the workout is a gap, not rest.
    public var measuredSeconds: Int { secondsBelowZones + zones.values.reduce(0, +) }

    /// Readings must come in order of time; others, and impossible values, are ignored.
    public mutating func add(_ sample: Sample) {
        guard sample.isHeartRate, sample.time > last?.time ?? .min else { return }
        if let last {
            let seconds = min(sample.time - last.time, Self.longestGap)
            if let zone = HeartRateZone(heartRate: last.value, maximum: maximum) {
                zones[zone, default: 0] += seconds
            } else {
                secondsBelowZones += seconds
            }
        }
        last = sample
    }

    /// Call at a pause: the time until the next reading then counts nowhere.
    public mutating func interrupt() {
        last = nil
    }
}
