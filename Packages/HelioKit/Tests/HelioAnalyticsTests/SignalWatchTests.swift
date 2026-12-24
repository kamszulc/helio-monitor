import Testing

@testable import HelioAnalytics

@Suite struct SignalWatchTests {
    /// 20 usual nights, then `nights` from `scoredDay` on. Nil is a missing night.
    private func states(_ nights: [((DayNumber) -> Night)?], usual: Int = 20) -> [SignalState?] {
        let later = nights.enumerated().compactMap { index, make in make?(scoredDay + index) }
        let states = SignalWatch(nights: usualNights(usual) + later).states
        return nights.indices.map { states[scoredDay + $0] }
    }

    private let usual: (DayNumber) -> Night = { makeNight($0) }
    private let fast: (DayNumber) -> Night = { makeNight($0, heartRate: 59) }
    private let warm: (DayNumber) -> Night = { makeNight($0, skin: 34.5) }

    @Test func needsFourteenNightsBeyondTheLastFiveDays() {
        #expect(states([fast], usual: 18) == [nil])
        #expect(states([fast], usual: 19) == [.watch])
    }

    @Test func singleFlags() {
        #expect(states([usual]) == [.usual])
        #expect(states([fast]) == [.watch])
        #expect(states([warm]) == [.watch])
        #expect(states([{ makeNight($0, skin: 34.4) }]) == [.usual])
        #expect(states([{ makeNight($0, breathing: 17) }]) == [.watch])
        #expect(states([{ makeNight($0, breathing: 18) }]) == [.alert])
        // A drop is not a flag.
        #expect(states([{ makeNight($0, heartRate: 45, skin: 33, breathing: 11) }]) == [.usual])
    }

    @Test func slightlyFasterHeartRateNeedsLowHRVToo() {
        #expect(states([{ makeNight($0, heartRate: 58) }]) == [.usual])
        #expect(states([{ makeNight($0, hrv: 30, heartRate: 58) }]) == [.watch])
        #expect(states([{ makeNight($0, hrv: 30) }]) == [.usual])
    }

    @Test func alerts() {
        #expect(states([fast, fast]) == [.watch, .alert])
        #expect(states([{ makeNight($0, heartRate: 59, skin: 34.5) }]) == [.alert])
        #expect(states([warm, warm, warm]) == [.watch, .watch, .alert])
        #expect(states([warm, usual, usual, usual, usual, warm, warm]).last == .alert)
        #expect(states([warm, usual, usual, usual, usual, usual, warm, warm]).last == .watch)
    }

    @Test func alertEndsAfterTwoQuietNights() {
        #expect(states([fast, fast, usual, usual]) == [.watch, .alert, .alert, .usual])
        #expect(states([fast, fast, usual, warm, usual]) == [.watch, .alert, .alert, .alert, .alert])
    }

    @Test func oneMissingNightIsBridgedAndTwoStartOver() {
        #expect(states([fast, nil, fast]) == [.watch, nil, .alert])
        #expect(states([fast, nil, nil, fast]) == [.watch, nil, nil, .watch])
        #expect(states([fast, fast, nil, nil, usual]) == [.watch, .alert, nil, nil, .usual])
        // A night that is not valid counts as missing.
        #expect(states([fast, { makeNight($0, hrv: nil, heartRate: 59) }, fast]) == [.watch, nil, .alert])
    }

    @Test func flaggedNightsDoNotBecomeUsual() {
        let states = states(Array(repeating: fast, count: 30))
        #expect(states.dropFirst().allSatisfy { $0 == .alert })
    }

    @Test func lastingChangeBecomesUsualInTheEnd() {
        #expect(states(Array(repeating: fast, count: 90)).last == .usual)
    }
}
