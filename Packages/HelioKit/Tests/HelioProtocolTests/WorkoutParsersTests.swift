import Foundation
import HelioLanguage
import HelioTestSupport
import Testing

@testable import HelioProtocol

/// Port of WorkoutParsersTest.kt and more. The files are one workout from unstrap's own strap (firmware 3.25.0.3).
@Suite(.timeLimit(.minutes(1))) struct WorkoutParsersTests {
    private static let start = 1_792_141_453
    private static let end = 1_792_142_584

    private func fixture(_ name: String) throws -> [UInt8] {
        let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let folder = root.appending(path: "third_party/unstrap/protocol/src/test/resources/workout")
        return [UInt8](try Data(contentsOf: folder.appending(path: name)))
    }

    private func chunk(_ type: HistoryType, _ payload: [UInt8], time: Int = start) -> HistoryChunk {
        HistoryChunk(type: type, firstRecordTime: HistoryTime(epochSeconds: time, timeZone: .gmt), payload: payload)
    }

    // MARK: Protobuf building blocks; every length and field number here is below 128 or given as bytes

    private func summary(_ fields: [UInt8]) throws -> WorkoutSummary {
        try WorkoutSummary(chunk(.workoutSummary, [0x00, 0x80] + fields))
    }

    private func message(_ key: [UInt8], _ body: [UInt8]) -> [UInt8] { key + [UInt8(body.count)] + body }

    private func float(_ key: UInt8, _ value: Float) -> [UInt8] {
        var writer = ByteWriter()
        writer.u8(key)
        writer.u32(value.bitPattern)
        return writer.bytes
    }

    private var strengthTraining: [UInt8] { message([0x1A], [0x08, 52]) }

    // MARK: Summary

    @Test func summary() throws {
        let chunk = chunk(.workoutSummary, try fixture("summary_5.bin"))
        let workout = try WorkoutSummary(chunk)
        #expect(workout.startTime == Self.start)
        #expect(workout.utcOffset == 0)
        #expect(workout.sportType == 223)
        #expect(workout.totalSeconds == 530)
        #expect(workout.exerciseSeconds == 530)
        #expect(workout.calories == 66)
        #expect(workout.averageHeartRate == 119)
        #expect(workout.maximumHeartRate == 132)
        #expect(workout.minimumHeartRate == 96)
        #expect(workout.aerobicTrainingEffect == 1)
        #expect(workout.anaerobicTrainingEffect.map(Float.init) == 0.1)
        #expect(workout.trainingLoad == 6)
        #expect(workout.vo2Max == nil)
        #expect(workout.steps == nil)
        #expect(chunk.cursorAfterWorkout == Self.start + 1)
    }

    @Test func summaryRejectsOldLayouts() {
        #expect(throws: WorkoutParseError.unsupportedVersion(0x0102)) {
            try WorkoutSummary(chunk(.workoutSummary, [2, 1, 0, 0]))
        }
    }

    @Test func everyCutSummaryIsAnErrorOrHasNoInventedValues() throws {
        let bytes = try fixture("summary_5.bin")
        let whole = try WorkoutSummary(chunk(.workoutSummary, bytes))
        for count in 0..<bytes.count {
            guard let cut = try? WorkoutSummary(chunk(.workoutSummary, Array(bytes.prefix(count)))) else { continue }
            #expect(cut.sportType == whole.sportType)
            #expect(cut.calories == nil || cut.calories == whole.calories)
            #expect(cut.averageHeartRate == nil || cut.averageHeartRate == whole.averageHeartRate)
            #expect(cut.trainingLoad == nil || cut.trainingLoad == whole.trainingLoad)
        }
    }

    @Test func missingFieldsAreNilAndTheChunkGivesTheStart() throws {
        let workout = try summary(strengthTraining)
        #expect(workout.startTime == Self.start)
        #expect(workout.sportType == 52)
        #expect(workout.totalSeconds == nil)
        #expect(workout.calories == nil)
        #expect(workout.averageHeartRate == nil)
        #expect(workout.aerobicTrainingEffect == nil)
        #expect(workout.trainingLoad == nil)
        #expect(workout.steps == nil)
    }

    @Test func unknownFieldsOfEveryWireTypeAreSkipped() throws {
        let unknown: [UInt8] =
            [0xC0, 0x3E, 0xFF, 0x01] + [0xC9, 0x3E, 1, 2, 3, 4, 5, 6, 7, 8] + [0xD2, 0x3E, 2, 0xFF, 0xFF]
            + [0xDD, 0x3E, 1, 2, 3, 4]
        let workout = try summary(unknown + strengthTraining + unknown + message([0x82, 0x01], [0x08, 66]))
        #expect(workout.sportType == 52)
        #expect(workout.calories == 66)
    }

    @Test func impossibleValuesAreNoData() throws {
        let heartRate = message([0x9A, 0x01], [0x08, 0, 0x10, 0xFF, 0x01, 0x18, 29])
        let other = message([0xAA, 0x01], float(0x25, .nan) + float(0x2D, 5.5) + [0x38, 0])
        // -1 as protobuf writes it, in a field declared unsigned.
        let calories = message([0x82, 0x01], [0x08] + [UInt8](repeating: 0xFF, count: 9) + [0x01])
        let workout = try summary(strengthTraining + heartRate + other + calories)
        #expect(workout.averageHeartRate == nil)
        #expect(workout.maximumHeartRate == nil)
        #expect(workout.minimumHeartRate == nil)
        #expect(workout.aerobicTrainingEffect == nil)
        #expect(workout.anaerobicTrainingEffect == nil)
        #expect(workout.vo2Max == nil)
        #expect(workout.calories == nil)
    }

    @Test func summaryWithoutSportOrWithBrokenProtobufIsRefused() {
        #expect(throws: WorkoutParseError.noSportType) { try summary(message([0x82, 0x01], [0x08, 66])) }
        #expect(throws: WorkoutParseError.malformed) { try summary([0x0B, 0x0C]) }
        #expect(throws: WorkoutParseError.malformed) { try summary([0x08] + [UInt8](repeating: 0xFF, count: 11)) }
        #expect(throws: WorkoutParseError.malformed) {
            try summary([0x12] + [UInt8](repeating: 0xFF, count: 9) + [0x01])
        }
        #expect(throws: WorkoutParseError.truncated) { try summary([0x1A, 5, 0x08]) }
        #expect(throws: WorkoutParseError.truncated) { try summary([]) }
    }

    // MARK: Detail

    @Test func detailHeartRate() throws {
        let detail = try WorkoutDetail(chunk(.workoutDetail, try fixture("detail_6.bin")))
        #expect(detail.heartRate.count == 1307)
        #expect(detail.heartRate.first == .init(time: 1_792_141_453_710, bpm: 96))
        // About one a second throughout, including the three minutes after the end.
        let gaps = zip(detail.heartRate, detail.heartRate.dropFirst()).map { $1.time - $0.time }
        #expect(gaps.allSatisfy { (400...4000).contains($0) })
        #expect(detail.heartRate.last.map { $0.time / 1000 } == 1_792_142_763)
        #expect(detail.events.map(\.code) == [1, 6])
    }

    private func timeNode(_ milliseconds: UInt64) -> [UInt8] {
        var writer = ByteWriter()
        writer.append([0x01, 12, 9, 9, 9, 9])
        writer.u64(milliseconds)
        return writer.bytes
    }

    @Test func detailEventCodeHasTwoBytes() throws {
        let detail = try WorkoutDetail(
            chunk(.workoutDetail, timeNode(1_792_141_453_000) + [0x04, 0x04, 0x0A, 0x00, 0x02, 0x01]))
        #expect(detail.events == [.init(time: 1_792_141_453_010, code: 0x0102)])
        #expect(detail.heartRate.isEmpty)
    }

    @Test func detailSkipsUnknownNodesAndSamplesWithoutTimeOrValue() throws {
        let early: [UInt8] = [0x08, 3, 0, 0, 100]
        let longTag: [UInt8] = [0x1F, 0x05, 2, 7, 7]
        let longLength: [UInt8] = [0x09, 0x82, 0x01, 0x00] + [UInt8](repeating: 8, count: 256)
        let samples: [UInt8] =
            [0x08, 3, 0xE8, 0x03, 101] + [0x08, 3, 0, 0, 0] + [0x08, 3, 0, 0, 0xFF] + [0x08, 1, 0]
        let base = 1_792_141_453_000
        let payload =
            early + timeNode(UInt64(base)) + longTag + longLength + samples
            // A time that is not real: what follows has no time.
            + timeNode(.max) + [0x08, 3, 0, 0, 102]
        let detail = try WorkoutDetail(chunk(.workoutDetail, payload))
        #expect(detail.heartRate == [.init(time: base + 1000, bpm: 101)])
    }

    @Test func cutDetailIsRefused() throws {
        let bytes = try fixture("detail_6.bin")
        #expect(throws: WorkoutParseError.truncated) {
            try WorkoutDetail(chunk(.workoutDetail, Array(bytes.dropLast())))
        }
        #expect(throws: WorkoutParseError.malformed) {
            try WorkoutDetail(chunk(.workoutDetail, [0x08, 0x84, 1, 1, 1, 1]))
        }
        #expect(throws: WorkoutParseError.malformed) {
            try WorkoutDetail(chunk(.workoutDetail, [0x1F, 0xFF, 0xFF, 0xFF, 0xFF]))
        }
    }

    // MARK: Effect

    @Test func effect() throws {
        let effect = try WorkoutEffect(chunk(.workoutEffect, try fixture("effect_59.bin"), time: Self.end))
        #expect(effect.endTime == Self.end)
        #expect(effect.userMaximumHeartRate == 191)
        #expect(effect.recoveryMinutes == 127)
        #expect(effect.vo2Max == nil)
        #expect(effect.lastValidVO2Max == nil)
        #expect(effect.aerobicTrainingEffect == 1)
        #expect(abs(try #require(effect.epoc) - 6.826) < 0.001)
        #expect(abs(try #require(effect.weeklyTrainingLoad) - 6.826) < 0.001)
        #expect(abs(try #require(effect.monthlyTrainingLoad) - 27.3) < 0.01)
        #expect(effect.optimalTrainingLoad == 54...182)
    }

    @Test func effectWithoutValuesOrCut() throws {
        let effect = try WorkoutEffect(
            chunk(.workoutEffect, [0x20, 0, 0x60, 90, 0x68, 10] + float(0x35, -1), time: Self.end))
        #expect(effect.endTime == Self.end)
        #expect(effect.userMaximumHeartRate == nil)
        #expect(effect.epoc == nil)
        #expect(effect.recoveryMinutes == nil)
        #expect(effect.optimalTrainingLoad == nil)
        let bytes = try fixture("effect_59.bin")
        #expect(throws: WorkoutParseError.truncated) {
            try WorkoutEffect(chunk(.workoutEffect, Array(bytes.dropLast())))
        }
        #expect(throws: WorkoutParseError.truncated) { try WorkoutEffect(chunk(.workoutEffect, [])) }
    }

    // MARK: Recovery

    private func recovery(_ start: Int, _ heartRate: [UInt8]) -> [UInt8] {
        var writer = ByteWriter()
        writer.u32(UInt32(start))
        writer.u32(UInt32(heartRate.count))
        writer.append(heartRate)
        return writer.bytes
    }

    @Test func recoveryStopsAtACutBlockAndAsksForItAgain() throws {
        let later = Self.start + 7200
        let payload = recovery(Self.start, [130, 0, 120, 255]) + recovery(later, [110, 100]).dropLast()
        let result = try WorkoutRecovery.parse(chunk(.recoveryHeartRate, payload))
        #expect(result.records == [.init(workoutStartTime: Self.start, heartRate: [130, nil, 120, nil])])
        #expect(result.nextCursor == Self.start + 1)
    }

    @Test func recoveryWithoutReadingsIsNoRecordButMovesOn() throws {
        let later = Self.start + 7200
        let result = try WorkoutRecovery.parse(
            chunk(.recoveryHeartRate, recovery(Self.start, []) + recovery(later, [0, 0])))
        #expect(result.records.isEmpty)
        #expect(result.nextCursor == later + 1)
    }

    @Test func recoveryWithNoWholeBlockIsRefused() {
        #expect(throws: WorkoutParseError.truncated) {
            try WorkoutRecovery.parse(chunk(.recoveryHeartRate, [1, 2, 3, 4, 0xFF, 0xFF, 0xFF, 0xFF, 100]))
        }
        #expect(throws: WorkoutParseError.truncated) { try WorkoutRecovery.parse(chunk(.recoveryHeartRate, [])) }
    }

    // MARK: Names

    @Test(
        .language(.polish),
        arguments: [(1, "Bieg na zewnątrz"), (52, "Trening siłowy"), (223, "Aktywność"), (9999, "Trening")])
    func sportName(id: Int, name: String) { #expect(WorkoutSport.name(for: id) == name) }

    @Test(
        .language(.english),
        arguments: [(1, "Outdoor run"), (52, "Strength training"), (223, "Activity"), (9999, "Workout")])
    func englishSportName(id: Int, name: String) { #expect(WorkoutSport.name(for: id) == name) }

    @Test(.language(.english)) func englishKindsAndCompany() {
        #expect(WorkoutKind.allCases.map(\.title) == ["BJJ", "Gym", "Home workout", "Running", "Cycling", "Other"])
        #expect(WorkoutCompany.allCases.map(\.title) == ["With partner", "Solo"])
        #expect(WorkoutKindLabel.Source.hour.name == "time of day")
    }

    // MARK: Fetching

    private actor Received {
        private(set) var workouts: [Result<StrapWorkout, WorkoutParseError>] = []
        private(set) var cursors: [Int] = []
        func add(_ workout: Result<StrapWorkout, WorkoutParseError>, _ cursor: Int) {
            workouts.append(workout)
            cursors.append(cursor)
        }
    }

    /// Fetches everything from a strap with these summaries and details, one workout per chunk.
    private func fetch(
        summaries: [SimulatedHistory.Record], details: [SimulatedHistory.Record], since: Int,
        faults: [SimulatedHistory.Fault?] = []
    ) async throws -> (received: Received, history: SimulatedHistory, result: HistoryResult) {
        let key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 })
        let strap = SimulatedStrap(authKey: key)
        let history = SimulatedHistory()
        await history.configure {
            $0.recordsPerChunk = 1
            $0.packetSize = 200
        }
        await history.set(.workoutSummary, records: summaries)
        await history.set(.workoutDetail, records: details)
        for fault in faults { await history.inject(fault) }
        await history.install(on: strap)
        let session = StrapSession(transport: strap, authKey: key)
        try await session.connect()
        let received = Received()
        let result = try await HistoryClient(session: session).fetchWorkouts(since: since, timeZone: .gmt) {
            await received.add($0, $1)
        }
        return (received, history, result)
    }

    @Test func detailIsAskedForWithTheCursorOfItsSummary() async throws {
        let since = Self.start - 3600
        let run = try await fetch(
            summaries: [.init(time: Self.start, bytes: try fixture("summary_5.bin"))],
            details: [.init(time: Self.start, bytes: try fixture("detail_6.bin"))], since: since)
        let workout = try #require(await run.received.workouts.first).get()
        #expect(workout.summary.startTime == Self.start)
        #expect(workout.detail?.heartRate.count == 1307)
        #expect(workout.detailRetryCursor == nil)
        // One second from what the strap's own effect record says, and far from start + totalSeconds.
        #expect(workout.endTime == Self.end - 1)
        #expect(await run.received.cursors == [Self.start + 1])
        #expect(run.result.cursor == Self.start + 1)
        let starts = await run.history.starts
        #expect(starts.map(\.type) == [.workoutSummary, .workoutDetail, .workoutSummary])
        #expect(starts.map(\.since) == [since, since, Self.start + 1])
    }

    @Test func anUnreadableSummaryDoesNotHoldBackTheNextOne() async throws {
        let odd = Self.start - 3600
        let run = try await fetch(
            summaries: [
                .init(time: odd, bytes: [1, 0, 0, 0]), .init(time: Self.start, bytes: try fixture("summary_5.bin")),
            ],
            details: [.init(time: Self.start, bytes: try fixture("detail_6.bin"))], since: odd - 60)
        let workouts = await run.received.workouts
        #expect(workouts.count == 2)
        #expect(workouts.first == .failure(.unsupportedVersion(1)))
        #expect(try workouts.last?.get().detail != nil)
        #expect(await run.received.cursors == [odd + 1, Self.start + 1])
    }

    @Test func detailOfALaterWorkoutIsNotTaken() async throws {
        let earlier = Self.start - 86_400
        let run = try await fetch(
            summaries: [
                .init(time: earlier, bytes: [0x00, 0x80] + strengthTraining),
                .init(time: Self.start, bytes: try fixture("summary_5.bin")),
            ],
            details: [.init(time: Self.start, bytes: try fixture("detail_6.bin"))], since: earlier)
        let workouts = try await run.received.workouts.map { try $0.get() }
        #expect(workouts.map { $0.detail == nil } == [true, false])
        #expect(workouts.first?.endTime == nil)
    }

    @Test func aDetailThatCannotBeFetchedLeavesTheSummaryAndACursor() async throws {
        let since = Self.start - 60
        let run = try await fetch(
            summaries: [.init(time: Self.start, bytes: try fixture("summary_5.bin"))],
            details: [.init(time: Self.start, bytes: try fixture("detail_6.bin"))], since: since,
            faults: [nil, .wrongChecksum, .wrongChecksum, .wrongChecksum])
        let workout = try #require(await run.received.workouts.first).get()
        #expect(workout.detail == nil)
        #expect(workout.detailRetryCursor == since)
        #expect(workout.endTime == Self.start + 530)
        #expect(run.result.cursor == Self.start + 1)
    }
}
