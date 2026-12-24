import Testing

@testable import HelioAnalytics

@Suite struct HeartRateZonesTests {
    private let maximum: MaximumHeartRate

    init() throws {
        maximum = try #require(MaximumHeartRate(tested: 190))
    }

    @Test(
        arguments: [
            (94.0, nil), (95, .one), (113.9, .one), (114, .two), (132, .two), (133, .three), (151, .three),
            (152, .four),
            (170, .four), (171, .five), (190, .five), (210, .five),
        ] as [(Double, HeartRateZone?)])
    func limits(heartRate: Double, expected: HeartRateZone?) {
        #expect(HeartRateZone(heartRate: heartRate, maximum: maximum) == expected)
    }

    /// Whatever the maximum, the limit on the screen is the first heart rate that counts.
    @Test func shownLimitsMatchTheCounting() throws {
        #expect(HeartRateZone.allCases.map { $0.lowerLimit(maximum: maximum) } == [95, 114, 133, 152, 171])
        for value in MaximumHeartRate.Rules.tested {
            let maximum = try #require(MaximumHeartRate(tested: value))
            for zone in HeartRateZone.allCases {
                let limit = Double(zone.lowerLimit(maximum: maximum))
                #expect(HeartRateZone(heartRate: limit, maximum: maximum) == zone)
                #expect(HeartRateZone(heartRate: limit - 1, maximum: maximum)?.rawValue ?? 0 == zone.rawValue - 1)
            }
        }
    }

    @Test func timeCountsForTheEarlierReading() {
        let times = ZoneTimes(workout([(0, 90), (1, 100), (3, 120), (7, 180), (8, 180)]), maximum: maximum)
        #expect(times.secondsBelowZones == 1)
        #expect(HeartRateZone.allCases.map(times.seconds(in:)) == [2, 4, 0, 0, 1])
        #expect(times.measuredSeconds == 8)
    }

    @Test func aGapCountsForAtMostFiveSeconds() {
        #expect(ZoneTimes(workout([(0, 120), (5, 120)]), maximum: maximum).seconds(in: .two) == 5)
        #expect(ZoneTimes(workout([(0, 120), (6, 120)]), maximum: maximum).seconds(in: .two) == 5)
        let gap = ZoneTimes(workout([(0, 120), (300, 180), (301, 180)]), maximum: maximum)
        #expect(gap.seconds(in: .two) == 5)
        #expect(gap.seconds(in: .five) == 1)
        #expect(gap.measuredSeconds == 6)
    }

    @Test func impossibleReadingsAreGaps() {
        let times = ZoneTimes(workout([(0, 120), (1, 0), (2, 255), (9, 120)]), maximum: maximum)
        #expect(times.seconds(in: .two) == 5)
        #expect(times.measuredSeconds == 5)
    }

    @Test func pausesAndTheTimeAfterTheEndDoNotCount() {
        let readings = (0..<40).map { ($0, 120.0) }
        let whole = ZoneTimes(workout(readings, end: 20), maximum: maximum)
        #expect(whole.measuredSeconds == 19)
        // 0 to 4 and 12 to 19.
        let paused = ZoneTimes(workout(readings, end: 20, pauses: [5..<12]), maximum: maximum)
        #expect(paused.measuredSeconds == 11)
        // A pause that falls between two readings.
        let short = ZoneTimes(workout([(0, 120), (1, 120), (4, 120), (5, 120)], pauses: [2..<4]), maximum: maximum)
        #expect(short.measuredSeconds == 2)
    }

    @Test func liveCountingGivesTheSame() {
        var live = ZoneTimes(maximum: maximum)
        for second in 0..<5 { live.add(Sample(time: second, value: 120)) }
        live.interrupt()
        for second in 12..<20 { live.add(Sample(time: second, value: 160)) }
        live.add(Sample(time: 3, value: 90))
        let readings = (0..<20).map { ($0, $0 < 5 ? 120.0 : 160) }
        #expect(live == ZoneTimes(workout(readings.reversed(), end: 20, pauses: [5..<12]), maximum: maximum))
        #expect(live.seconds(in: .two) == 4)
        #expect(live.seconds(in: .four) == 7)
    }

    @Test func noReadingsIsNoTime() {
        #expect(ZoneTimes(workout([]), maximum: maximum).measuredSeconds == 0)
        #expect(ZoneTimes(workout([(0, 120)]), maximum: maximum).measuredSeconds == 0)
    }

    private func workout(_ readings: [(Int, Double)], end: Int = 1000, pauses: [Range<Int>] = []) -> WorkoutInput {
        WorkoutInput(start: 0, end: end, pauses: pauses, heartRate: readings.map { Sample(time: $0.0, value: $0.1) })
    }
}
