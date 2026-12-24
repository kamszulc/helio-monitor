import Testing

@testable import HelioAnalytics

@Suite struct StrapTrainingsTests {
    /// 60 at rest, 180 at most: effort begins at 108, for walking at 120.
    private static let reserve = MaximumHeartRate(tested: 180).flatMap {
        HeartRateReserve(resting: 60, maximum: $0, sex: nil)
    }

    /// - Parameter idle: How long the strap went on recording, in minutes.
    private func activity(
        at minute: Int, minutes: Int, heartRate: Double? = 140, steps: Double = 0, sport: Int? = nil, idle: Int = 10,
        reserve: HeartRateReserve? = reserve, window: ClosedRange<Int>? = nil,
        confirmation: StrapActivity.Confirmation? = nil
    ) -> StrapActivity {
        let start = 1_000_000 * 60 + minute * 60
        let end = start + minutes * 60
        let times = stride(from: start, to: end + idle * 60, by: 60)
        return StrapActivity(
            start: start, activeSeconds: minutes * 60, recordingEnd: end + idle * 60, sport: sport,
            heartRate: times.compactMap { time in
                heartRate.map { Sample(time: time, value: time < end ? $0 : 75) }
            },
            steps: times.map { Sample(time: $0, value: $0 < end ? steps : 0) }, reserve: reserve,
            window: window.map { 60_000_000 + $0.lowerBound * 60..<60_000_000 + $0.upperBound * 60 },
            confirmation: confirmation)
    }

    @Test func nothingHidesWhatTheUserConfirmed() {
        let easy = activity(at: 0, minutes: 10, heartRate: 80, confirmation: .init(kind: "bjj"))
        #expect(StrapTrainings([easy]).trainings.map(\.records) == [[easy]])
        // Two kinds are two trainings; a record nobody named joins the first.
        let next = activity(at: 15, minutes: 20)
        let other = activity(at: 40, minutes: 20, confirmation: .init(kind: "gym"))
        #expect(StrapTrainings([easy, next, other]).trainings.map(\.records) == [[easy, next], [other]])
    }

    @Test func onlyTheChosenPartCounts() throws {
        let cut = StrapActivity.Confirmation()
        let whole = activity(at: 0, minutes: 60, window: 10...20, confirmation: cut)
        let training = try #require(StrapTrainings([whole]).trainings.first)
        #expect(training.activeSeconds == 600)
        #expect(training.start == training.recordedStart + 600)
        #expect(training.recordedEnd == training.recordedStart + 3600)
        // Of two joined records, one is left out completely.
        let late = activity(at: 65, minutes: 30, window: 10...20, confirmation: cut)
        let found = StrapTrainings([whole, late])
        #expect(found.trainings.map(\.records) == [[whole]])
        // It still belongs to the recording, so the cut can be taken back.
        #expect(found.trainings.map(\.cutOut) == [[late]])
        #expect(found.trainings.first?.recordedEnd == late.recordedEnd)
        #expect(found.hidden.isEmpty)
        #expect(StrapTrainings([late]).hidden == [late])
    }

    @Test func stairsAndWalksAreNotTrainings() {
        let stairs = activity(at: 0, minutes: 5, heartRate: 150, steps: 70)
        let walk = activity(at: 200, minutes: 30, heartRate: 115, steps: 100)
        let cleaning = activity(at: 400, minutes: 40, heartRate: 100, steps: 20)
        let found = StrapTrainings([stairs, walk, cleaning])
        #expect(found.trainings.isEmpty)
        #expect(found.hidden == [stairs, walk, cleaning])
        // The same heart rate without walking, and a run.
        #expect(StrapTrainings([activity(at: 0, minutes: 30, heartRate: 115)]).trainings.count == 1)
        #expect(StrapTrainings([activity(at: 0, minutes: 30, heartRate: 150, steps: 160)]).trainings.count == 1)
    }

    @Test func aTrainingInThreeRecordsIsOne() throws {
        let records = [
            activity(at: 0, minutes: 25), activity(at: 36, minutes: 20, heartRate: 160),
            activity(at: 65, minutes: 25, idle: 0),
        ]
        let found = StrapTrainings(records.reversed())
        let training = try #require(found.trainings.first)
        #expect(found.trainings.count == 1)
        #expect(found.hidden.isEmpty)
        #expect(training.records == records)
        #expect(training.start == records[0].start)
        #expect(training.end == records[0].start + 90 * 60)
        #expect(training.pauses.map(\.count) == [11 * 60, 9 * 60])
        #expect(training.activeSeconds == 70 * 60)
    }

    /// The pause is counted from the end of the effort, not of the recording.
    @Test func aLongPauseMakesTwoTrainings() {
        func count(pause: Int) -> Int {
            StrapTrainings([activity(at: 0, minutes: 30), activity(at: 30 + pause, minutes: 30)]).trainings.count
        }
        #expect(count(pause: 20) == 1)
        #expect(count(pause: 21) == 2)
    }

    @Test func theWayThereAndBackIsNotPartOfTheTraining() {
        let way = activity(at: 0, minutes: 8, heartRate: 105, steps: 100)
        let training = activity(at: 20, minutes: 60)
        let back = activity(at: 92, minutes: 12, heartRate: 105, steps: 100)
        let found = StrapTrainings([way, training, back])
        #expect(found.trainings.map(\.records) == [[training]])
        #expect(found.hidden == [way, back])
    }

    @Test func fifteenMinutesIsTheLimit() {
        #expect(StrapTrainings([activity(at: 0, minutes: 14)]).trainings.isEmpty)
        #expect(StrapTrainings([activity(at: 0, minutes: 15)]).trainings.count == 1)
        // The ten minutes the strap waited do not help.
        #expect(activity(at: 0, minutes: 14).activeSeconds == 14 * 60)
    }

    @Test func aChosenSportNeedsNoEffort() {
        #expect(StrapTrainings([activity(at: 0, minutes: 30, heartRate: 80, sport: 60)]).trainings.count == 1)
        #expect(StrapTrainings([activity(at: 0, minutes: 10, sport: 60, idle: 0)]).trainings.isEmpty)
        // Two chosen sports stay apart, also with something in between.
        let found = StrapTrainings([
            activity(at: 0, minutes: 30, sport: 1, idle: 0), activity(at: 35, minutes: 20, idle: 0),
            activity(at: 60, minutes: 30, sport: 52, idle: 0),
        ])
        #expect(found.trainings.map(\.records.count) == [2, 1])
    }

    /// Not known is not the same as too easy.
    @Test func missingDataHidesNothing() {
        #expect(StrapTrainings([activity(at: 0, minutes: 20, heartRate: nil)]).trainings.count == 1)
        #expect(StrapTrainings([activity(at: 0, minutes: 20, heartRate: 80, reserve: nil)]).trainings.count == 1)
        #expect(StrapTrainings([activity(at: 0, minutes: 20, heartRate: 80)]).trainings.isEmpty)
        let endless = StrapActivity(start: 0, activeSeconds: nil, recordingEnd: nil, sport: nil)
        let found = StrapTrainings([endless, activity(at: 0, minutes: 20)])
        #expect(found.trainings.count == 2)
        #expect(found.trainings[0].end == nil)
        #expect(found.trainings[0].activeSeconds == nil)
    }

    @Test func onlyTheWaitIsCutOff() {
        let long = StrapActivity(start: 0, activeSeconds: 60, recordingEnd: 3600, sport: nil)
        #expect(long.end == 3000)
        #expect(StrapActivity(start: 0, activeSeconds: 60, recordingEnd: 3600, sport: 1).end == 3600)
        #expect(StrapActivity(start: 0, activeSeconds: nil, recordingEnd: 3600, sport: nil).end == 3600)
    }
}
