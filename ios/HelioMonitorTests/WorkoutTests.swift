import Foundation
import HelioAnalytics
import HelioBLE
import HelioDemo
import HelioProtocol
import HelioSync
import Observation
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor
@testable import HelioStore

private let start = 1_797_980_400
private let maximum = MaximumHeartRate(tested: 180)!

/// Waits for something that happens in other tasks.
@MainActor private func eventually(_ condition: () async throws -> Bool) async rethrows -> Bool {
    for _ in 0..<400 {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

/// A strap that, like the real one, sends the same readings to everybody who listens.
@MainActor @Observable private final class FakeStrap: StrapSource {
    let state = StrapService.State.running
    var isConnected = true
    var bluetooth: BluetoothStatus { isConnected ? .connected : .searching }
    let isSyncing = false
    let progress: SyncProgress? = nil
    let lastReport: SyncReport? = nil
    let finishedSyncs = 0
    let failure: (any Error)? = nil
    let log = ConnectionLog()
    private(set) var started = 0
    @ObservationIgnored private var listeners: [Int: AsyncThrowingStream<HeartRateSample, any Error>.Continuation] = [:]

    var listenerCount: Int { listeners.count }

    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? {
        guard isConnected else { return nil }
        let (stream, output) = AsyncThrowingStream<HeartRateSample, any Error>.makeStream()
        started += 1
        let id = started
        listeners[id] = output
        output.onTermination = { [weak self] _ in Task { @MainActor in self?.listeners[id] = nil } }
        return stream
    }

    func send(_ bpm: Int?, at time: Int) {
        for listener in listeners.values {
            listener.yield(HeartRateSample(date: Date(timeIntervalSince1970: TimeInterval(time)), bpm: bpm))
        }
    }

    func loseLink() {
        isConnected = false
        for listener in listeners.values { listener.finish(throwing: StrapError.notConnected) }
        listeners = [:]
    }

    func readStrap() async -> StrapReading? {
        StrapReading(batteryLevel: 71, isCharging: false, firmware: nil, date: .now)
    }
    func setKey(_ key: AuthKey) async throws {}
    func removeKey() async throws {}
    private(set) var syncRequests = 0
    func syncNow() async { syncRequests += 1 }
    func stop() async {}
}

extension FakeStrap: WorkoutFeed {
    func batteryLevel() async -> Int? { isConnected ? 71 : nil }
    func requestSync() async { await syncNow() }
}

/// A recorder on a clock the test moves.
@MainActor private final class Stage {
    var time = start
    let strap = FakeStrap()
    let database: HelioDatabase

    init() async throws {
        database = try HelioDatabase()
        try await database.save(UserProfile(maximumHeartRate: 180))
    }

    func recorder(silence: Duration = .seconds(30)) -> WorkoutRecorder {
        WorkoutRecorder(
            feed: strap, database: { [database] in database }, retryPause: .milliseconds(10), silence: silence,
            now: { [unowned self] in Date(timeIntervalSince1970: TimeInterval(time)) })
    }

    /// One reading a second, until all of them have arrived.
    func measure(_ seconds: Int, _ bpm: Int, with recorder: WorkoutRecorder) async {
        #expect(await eventually { strap.listenerCount > 0 })
        for _ in 0..<seconds {
            strap.send(bpm, at: time)
            time += 1
        }
        #expect(await eventually { recorder.lastSample?.date.timeIntervalSince1970 == TimeInterval(time - 1) })
    }

    func history() async throws -> WorkoutHistory {
        let day = CalendarDay(epochSeconds: start, timeZone: .current)
        let days = CalendarDay(DayNumber(day) - 2)...CalendarDay(DayNumber(day) + 2)
        return WorkoutHistory(
            phone: try await database.phoneWorkouts(in: days), strap: try await database.strapTrainings(in: days))
    }

    func readings(from time: Int = start) async throws -> Int {
        try await database.phoneWorkoutHeartRate(startingAt: time).count
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkoutRecorderTests {
    /// Out of range for two minutes: the saved workout is the one seen live, and the gap stays a gap.
    @Test func savedWorkoutIsTheOneSeenLive() async throws {
        let stage = try await Stage()
        let recorder = stage.recorder()
        await recorder.start()
        await stage.measure(200, 120, with: recorder)
        #expect(recorder.beatsPerMinute == 120)

        await recorder.pause()
        await stage.measure(60, 90, with: recorder)
        await recorder.resume()
        await stage.measure(100, 150, with: recorder)

        stage.strap.loseLink()
        stage.time += 120
        #expect(recorder.beatsPerMinute == nil)
        #expect(recorder.recording != nil)
        stage.strap.isConnected = true
        await stage.measure(100, 170, with: recorder)

        let live = WorkoutFigures(try #require(recorder.recording).input(at: stage.time), maximum: recorder.maximum)
        #expect(stage.strap.syncRequests == 0)
        #expect(await recorder.finish() == start)
        #expect(stage.strap.syncRequests == 1)
        #expect(recorder.recording == nil && recorder.failure == nil)
        #expect(await eventually { stage.strap.listenerCount == 0 })

        let entry = try #require(try await stage.history().entries.first)
        let saved = try await WorkoutRecord.load(entry, from: stage.database)
        #expect(saved.figures == live)
        #expect(live.activeSeconds == 520 && live.pausedSeconds == 60)
        #expect(live.gaps.map(\.count) == [121])
        #expect(entry.activeSeconds == 520)
        #expect(live.zones?.seconds(in: .two) == 199)
        #expect(live.zones?.seconds(in: .five) == 99)
        #expect(entry.phone?.workout.batteryAtEnd == 71)
        // The gap breaks the line, and so does the pause.
        let points = WorkoutTrace.points(try #require(saved.input))
        #expect(points.split { $0.value == nil }.count == 3)
    }

    @Test func leavingTodayDoesNotStopAWorkout() async throws {
        let stage = try await Stage()
        let recorder = stage.recorder()
        await recorder.start()
        #expect(await eventually { stage.strap.listenerCount == 1 })
        let strap = StrapModel(source: stage.strap, database: stage.database)
        let today = LiveHeartRate()
        let visit = Task { await today.follow(strap) }
        #expect(await eventually { stage.strap.listenerCount == 2 })
        await stage.measure(5, 130, with: recorder)
        #expect(await eventually { today.beatsPerMinute == 130 })

        visit.cancel()
        await visit.value
        #expect(await eventually { stage.strap.listenerCount == 1 })
        await stage.measure(5, 140, with: recorder)
        #expect(recorder.recording?.heartRate.count == 10)
        // It was the same stream all the time.
        #expect(stage.strap.started == 2)
    }

    @Test func aWorkoutGoesOnAfterTheAppWasEnded() async throws {
        let stage = try await Stage()
        var recorder: WorkoutRecorder? = stage.recorder()
        await recorder?.start()
        await stage.measure(50, 120, with: try #require(recorder))
        #expect(try await eventually { try await stage.readings() == 50 })
        let row = try #require(try await stage.database.unfinishedPhoneWorkouts().first)
        #expect(row.maximumHeartRate == 180)
        recorder = nil
        #expect(await eventually { stage.strap.listenerCount == 0 })

        stage.time += 300
        let next = stage.recorder()
        await next.restore()
        #expect(next.recording?.start == start && next.maximum?.value == 180)
        await stage.measure(10, 150, with: next)
        #expect(next.recording?.heartRate.count == 60)
        #expect(await next.finish() == start)
        #expect(try await stage.readings() == 60)
        let entry = try #require(try await stage.history().entries.first)
        #expect(try await WorkoutRecord.load(entry, from: stage.database).figures?.gaps.count == 1)
    }

    @Test func theKindIsKeptFromTheStart() async throws {
        let stage = try await Stage()
        do {
            let recorder = stage.recorder()
            await recorder.start(kind: .bjj)
            #expect(recorder.kind == WorkoutKindLabel(.bjj, .manual))
            await recorder.setKind(.gym, source: .place)
            #expect(recorder.kind == WorkoutKindLabel(.bjj, .manual))
            await stage.measure(120, 120, with: recorder)
        }
        let recorder = stage.recorder()
        await recorder.restore()
        #expect(recorder.kind == WorkoutKindLabel(.bjj, .manual))
        let saved = try #require(await recorder.finish())
        #expect(recorder.kind == nil)
        var entry = try #require(try await stage.history().entries.first)
        #expect(entry.title == "BJJ")

        // Only the second minute.
        try await stage.database.setWindow(saved + 60..<saved + 120, of: entry.reference)
        let id = entry.id
        entry = try #require(try await stage.history()[id])
        #expect(entry.activeSeconds == 60)
        let record = try await WorkoutRecord.load(entry, from: stage.database)
        #expect(record.figures?.activeSeconds == 60)
        #expect(record.figures?.averageHeartRate == 120)

        try await stage.database.deleteWorkout(phone: saved)
        #expect(try await stage.history().entries.isEmpty)
    }

    @Test func aPausedWorkoutStaysPausedAfterTheAppWasEnded() async throws {
        let stage = try await Stage()
        let first = stage.recorder()
        await first.start()
        await stage.measure(20, 120, with: first)
        #expect(try await eventually { try await stage.readings() == 20 })
        await first.pause()
        let next = stage.recorder()
        await next.restore()
        #expect(next.recording?.pausedSince == start + 20)
        #expect(next.recording?.heartRate.count == 20)
    }

    @Test func aForgottenWorkoutEndsAtItsLastReading() async throws {
        let stage = try await Stage()
        let recorder = stage.recorder()
        await recorder.start()
        await stage.measure(50, 120, with: recorder)
        #expect(try await eventually { try await stage.readings() == 50 })
        stage.time += WorkoutRecorder.longestAbsence + 60
        let next = stage.recorder()
        await next.restore()
        #expect(next.recording == nil)
        #expect(try await stage.history().entries.first?.activeSeconds == 50)

        // One without any reading is not worth keeping.
        let empty = PhoneWorkout(startTime: start + 60, utcOffset: 0, maximumHeartRate: nil)
        try await stage.database.startPhoneWorkout(empty)
        await next.restore()
        #expect(try await stage.database.unfinishedPhoneWorkouts().isEmpty)
        #expect(try await stage.history().entries.count == 1)
    }

    @Test func aSilentStrapIsAskedAgain() async throws {
        let stage = try await Stage()
        let recorder = stage.recorder(silence: .milliseconds(60))
        await recorder.start()
        #expect(await eventually { stage.strap.started >= 3 })
        #expect(stage.strap.listenerCount <= 2)
        await recorder.discard()
        #expect(recorder.recording == nil)
        #expect(try await stage.database.unfinishedPhoneWorkouts().isEmpty)
    }

    @Test func noPulseIsNotZero() async throws {
        let stage = try await Stage()
        let recorder = stage.recorder()
        await recorder.start()
        #expect(await eventually { stage.strap.listenerCount == 1 })
        stage.strap.send(nil, at: stage.time)
        #expect(await eventually { recorder.lastSample != nil })
        #expect(recorder.beatsPerMinute == nil && recorder.recording?.heartRate.isEmpty == true)
    }

    @Test func deletingAllDataEndsTheRecording() async throws {
        let stage = try await Stage()
        let recorder = stage.recorder()
        await recorder.start()
        await stage.measure(5, 120, with: recorder)
        try await stage.database.eraseAllData()
        stage.strap.send(120, at: stage.time)
        #expect(await eventually { recorder.recording == nil })

        await recorder.start()
        await recorder.pause()
        try await stage.database.eraseAllData()
        await recorder.restore()
        #expect(recorder.recording == nil)
    }
}

@Suite struct WorkoutHistoryTests {
    private func phone(_ from: Int, _ to: Int) -> StoredPhoneWorkout {
        StoredPhoneWorkout(
            workout: PhoneWorkout(startTime: start + from, utcOffset: 3600, maximumHeartRate: 180, endTime: start + to),
            endTime: start + to, averageHeartRate: 130)
    }

    private func strap(_ from: Int, _ to: Int?, sport: Int = 52, average: Int = 128) -> StoredWorkout {
        StoredWorkout(
            summary: WorkoutSummary(
                startTime: start + from, utcOffset: 3600, sportType: sport, sportSubtype: nil,
                totalSeconds: to.map { $0 - from }, exerciseSeconds: nil, calories: 300, averageHeartRate: average,
                maximumHeartRate: 160, minimumHeartRate: nil, aerobicTrainingEffect: 2.5, anaerobicTrainingEffect: nil,
                trainingLoad: nil, vo2Max: nil, steps: nil),
            endTime: to.map { start + $0 }, hasDetail: false, effect: nil, recovery: nil)
    }

    @Test(.language(.polish)) func overlappingRecordingsAreOneWorkout() {
        let history = WorkoutHistory(
            phone: [phone(0, 3600), phone(10_000, 11_000)],
            strap: StoredTrainings([
                strap(-60, 3500),  // The same workout.
                strap(5000, 7000, sport: 223),  // Later than a break in a training.
                strap(10_100, 10_400), strap(10_500, 10_900),  // In two pieces, too short for the list.
                strap(10_950, nil),  // Nobody knows its end.
                strap(20_000, 21_000, sport: 9999),
                strap(30_000, 30_300, sport: 223),  // Stairs.
            ]))
        #expect(history.entries.map(\.start) == [20_000, 10_000, 5000, 0].map { start + $0 })
        #expect(history.entries.map(\.strap.count) == [1, 3, 1, 1])
        #expect(history.entries.map(\.title) == ["Bez rodzaju", "Siłownia", "Bez rodzaju", "Siłownia"])
        #expect(
            history.entries.map(\.source) == ["z opaski", "z telefonu i opaski", "z opaski", "z telefonu i opaski"])
        #expect(Set(history.entries.map(\.id)).count == 4)
        #expect(history.hiddenCount == 1)
    }

    @Test func aStrapWorkoutBelongsToOnePhoneWorkout() {
        let history = WorkoutHistory(
            phone: [phone(0, 1000), phone(1010, 4000)], strap: StoredTrainings([strap(0, 4000)]))
        #expect(history.entries.map(\.strap.count) == [1, 0])
    }

    /// One mark for both recordings, and for a training however its records are joined or cut.
    @Test(.language(.polish)) func oneWorkoutHasOneMark() async throws {
        let database = try HelioDatabase()
        func save(_ from: Int, _ to: Int) async throws {
            try await database.save(
                .success(StrapWorkout(summary: strap(from, to).summary, detail: nil, detailRetryCursor: nil)),
                nextCursor: start + to)
        }
        func entries() async throws -> [WorkoutEntry] {
            let day = CalendarDay(epochSeconds: start, timeZone: .current)
            let days = CalendarDay(DayNumber(day) - 1)...CalendarDay(DayNumber(day) + 1)
            return WorkoutHistory(
                phone: try await database.phoneWorkouts(in: days), strap: try await database.strapTrainings(in: days)
            ).entries
        }
        func mark(_ company: WorkoutCompany?) async throws {
            let entry = try #require(try await entries().first)
            try await database.setCompany(
                company, of: entry.reference, alsoRecordedAt: entry.phone == nil ? [] : entry.strapStarts)
        }
        try await save(0, 1800)
        try await mark(.partner)
        // The next sync brings the rest of it, then the user cuts off the marked record.
        try await save(2000, 3600)
        #expect(try await entries().map(\.strap.count) == [2])
        #expect(try await entries().map(\.company) == [.partner])
        try await database.setWindow(start + 2100..<start + 3600, of: try await entries()[0].reference)
        #expect(try await entries().map(\.company) == [.partner])
        try await database.setWindow(nil, of: try await entries()[0].reference)

        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: nil, endTime: start + 3600))
        #expect(try await entries().map(\.source) == ["z telefonu i opaski"])
        #expect(try await entries().map(\.company) == [.partner])
        try await mark(.alone)
        #expect(try await entries().map(\.company) == [.alone])
        // Taken back everywhere: the old mark of the strap does not show up again.
        try await mark(nil)
        #expect(try await entries().map(\.company) == [nil])
    }

    @Test(.language(.polish)) func filtersOfKindAndCompanyAddUp() {
        func entry(_ from: Int, _ company: WorkoutCompany?, sport: Int) -> WorkoutEntry {
            var workout = strap(from, from + 1800, sport: sport)
            workout.company = company
            return WorkoutHistory(phone: [], strap: StoredTrainings([workout])).entries[0]
        }
        let entries = [
            entry(0, .partner, sport: 52), entry(10_000, .alone, sport: 52), entry(20_000, nil, sport: 52),
            entry(30_000, .partner, sport: 17),
        ]
        let gym = KindChoice(kind: .gym)
        #expect(entries.chosen(nil).count == 4)
        #expect(entries.chosen(nil, .partner).count == 2)
        // Not marked is not alone.
        #expect(entries.chosen(nil, .alone).map(\.start) == [start + 10_000])
        let totals = WorkoutTotals(entries.chosen(gym, .partner))
        #expect(totals.count == 1)
        #expect(totals.seconds == 1800)
        #expect(totals.calories == 300)
        #expect(entries.chosen(KindChoice(kind: .other), .alone).isEmpty)
        #expect(WorkoutText.spoken(entries[0], moment: "dziś").hasPrefix("Siłownia, z partnerem, dziś"))
        #expect(
            WorkoutText.spoken(entries[0], moment: "dziś", partner: "Ania").hasPrefix("Siłownia, z kim: Ania, dziś"))
        #expect(WorkoutText.spoken(entries[2], moment: "dziś").hasPrefix("Siłownia, dziś"))
    }

    @Test(.language(.polish)) func aTrainingInPiecesAddsUp() throws {
        let history = WorkoutHistory(
            phone: [],
            strap: StoredTrainings([
                strap(0, 1800, sport: 223, average: 120), strap(2400, 3000, sport: 223, average: 160),
            ]))
        let entry = try #require(history.entries.first)
        #expect(history.entries.count == 1)
        #expect(entry.activeSeconds == 2400)
        #expect(entry.averageHeartRate == 130)
        #expect(entry.highestHeartRate == 160)
        #expect(entry.calories == 600)
        #expect(entry.title == "Bez rodzaju")
    }

    @Test(.language(.polish)) func aShortWorkoutOfThePhoneStays() {
        let history = WorkoutHistory(phone: [phone(0, 600)], strap: StoredTrainings([strap(60, 500, sport: 223)]))
        #expect(history.entries.map(\.source) == ["z telefonu i opaski"])
        #expect(history.hiddenCount == 0)
    }

    @Test(.language(.polish)) func aWorkoutSaysWhatItWas() throws {
        let history = WorkoutHistory(
            phone: [phone(0, 3600)],
            strap: StoredTrainings([
                strap(0, 3500), strap(20_000, 22_000, sport: 17), strap(40_000, 42_000, sport: 223),
            ]))
        #expect(history.entries.map(\.title) == ["Bez rodzaju", "Inny", "Siłownia"])
        #expect(history.entries.map(\.unusualSport) == [nil, "Tenis", nil])
        let spoken = history.entries.map { WorkoutText.spoken($0, moment: "dziś") }
        #expect(spoken[0].hasPrefix("Bez rodzaju, dziś, z opaski"))
        #expect(spoken[1].hasPrefix("Inny, Tenis, dziś"))
        #expect(spoken[2].hasPrefix("Siłownia, dziś, z telefonu i opaski"))
        #expect(WorkoutText.deletion(history.entries[2]).contains("Zapis z telefonu zniknie"))
        #expect(!WorkoutText.deletion(history.entries[0]).contains("telefonu"))
    }

    @Test func theTimeStaysWithinTheRecording() {
        let recorded = start + 5..<start + 3605
        func range(_ from: Int, _ to: Int) -> Range<Int>? {
            WorkoutTimeEditor.range(
                from: Date(timeIntervalSince1970: TimeInterval(start + from)),
                to: Date(timeIntervalSince1970: TimeInterval(start + to)), in: recorded)
        }
        // The pickers know only whole minutes.
        #expect(range(0, 3600) == recorded)
        #expect(range(600, 1200) == start + 600..<start + 1200)
        #expect(range(-600, 9000) == recorded)
        #expect(range(1200, 1200) == nil)
        #expect(range(1200, 600) == nil)
    }

    @Test(.language(.polish)) func theListSaysWhatIsHidden() {
        #expect(WorkoutText.listNote(hidden: 0) == nil)
        #expect(WorkoutText.listNote(hidden: 2)!.contains("Ukryte: 2 zapisy z opaski, bo to ruch krótszy niż 15 minut"))
    }

    @Test(.language(.polish)) func wording() {
        #expect(WorkoutText.clock(0) == "0:00")
        #expect(WorkoutText.clock(1471) == "24:31")
        #expect(WorkoutText.clock(3725) == "1:02:05")
        #expect(WorkoutText.spokenClock(3725) == "1 godzina 2 minuty 5 sekund")
        #expect(WorkoutText.average(nil) == "bez tętna")
        #expect(ZoneRung.five.limits(maximum: maximum) == "od 162")
        #expect(ZoneRung.three.limits(maximum: maximum) == "126–143")
        #expect(ZoneRung.below.limits(maximum: maximum) == "do 89")
        #expect(ZoneRung(heartRate: 126, maximum: maximum) == .three)
        #expect(ZoneRung(heartRate: 89, maximum: maximum) == .below)
    }

    @Test func aLongTraceStaysShort() {
        let readings = (0..<10_800).filter { !(4000..<4120).contains($0) }
            .map { Sample(time: start + $0, value: 140) }
        let points = WorkoutTrace.points(WorkoutInput(start: start, end: start + 10_800, heartRate: readings))
        #expect(points.count == 240)
        #expect(points.split { $0.value == nil }.count == 2)
        #expect(WorkoutTrace.points(WorkoutInput(start: start, end: start)).isEmpty)
    }
}

/// Every state laid out without looking at it.
@MainActor @Suite(.timeLimit(.minutes(2))) struct WorkoutScreenTests {
    private static let widths: [CGFloat] = [375, 440]
    private static let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility5]

    /// What does not fit makes a view wider than the phone.
    private func expectFits(_ view: some View, _ name: String) {
        for width in Self.widths {
            for size in Self.sizes {
                let content = view.dynamicTypeSize(size).frame(maxWidth: .infinity)
                let fitted = UIHostingController(rootView: content)
                    .sizeThatFits(in: CGSize(width: width - 2 * DS.Spacing.screen, height: 20_000))
                #expect(fitted.width <= width - 2 * DS.Spacing.screen + 0.5, "\(name) \(width) \(size)")
                #expect(fitted.height > 0, "\(name) \(width) \(size)")
            }
        }
    }

    private func recording(_ seconds: Int, isPaused: Bool = false) -> WorkoutRecording {
        var recording = WorkoutRecording(start: start)
        for second in 0..<seconds where !(600..<720).contains(second) {
            _ = recording.add(Sample(time: start + second, value: Double(80 + second * 100 / max(seconds, 1))))
        }
        if isPaused { recording.pause(at: start + seconds) }
        return recording
    }

    @Test func aRunningWorkoutFitsEveryPhoneAndTextSize() {
        for (name, recording, maximum, bpm, isConnected) in [
            ("just started", recording(0), maximum, nil, true),
            ("running", recording(3000), maximum, 188, true),
            ("ten hours", recording(36_000), maximum, 104, true),
            ("out of range", recording(3000), maximum, nil, false),
            ("paused", recording(3000, isPaused: true), maximum, 96, true),
            ("no profile", recording(3000), nil, 140, true),
        ] as [(String, WorkoutRecording, MaximumHeartRate?, Int?, Bool)] {
            let view = WorkoutLiveView(
                recording: recording, maximum: maximum, beatsPerMinute: bpm, isConnected: isConnected,
                time: (recording.heartRate.last?.time ?? start) + 30)
            expectFits(view, name)
            #expect((view.note == nil) == (name == "running" || name == "ten hours" || name == "no profile"))
        }
        for failure in [WorkoutRecorder.Failure.start, .save, .finish] {
            expectFits(WorkoutWarning(text: failure.message), "\(failure)")
        }
        for kind in [WorkoutKind?.none] + WorkoutKind.allCases {
            expectFits(KindMenu(kind: kind) { _ in }, kind.title)
            expectFits(KindRow(kind: kind, detail: "następnego treningu") { _ in }, kind.title)
        }
        for company in [WorkoutCompany?.none] + WorkoutCompany.allCases {
            expectFits(CompanyRow(company: company) { _ in }, company?.title ?? "no mark")
            expectFits(
                CompanyRow(company: company) { _ in }
                    .environment(\.partnerName, String(repeating: "Ania ", count: 5)), "long name")
        }
        expectFits(PulseHeader(beatsPerMinute: nil, maximum: nil, note: LiveHeartRate().note), "waiting")
    }

    @Test func numbersStayOnOneLine() {
        let width = Self.widths[0] - 2 * DS.Spacing.screen
        func natural(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.fixedSize().dynamicTypeSize(.accessibility5))
                .sizeThatFits(in: CGSize(width: 20_000, height: 20_000)).width
        }
        #expect(
            natural(Text("188").font(DS.Typography.display(DS.Size.pulseNumberMax, limit: DS.Size.pulseNumberMax)))
                <= width)
        #expect(natural(Text("10:02:05").font(DS.Typography.value)) <= width)
    }

    @Test(.language(.polish)) func theKindSaysWhereItIsFrom() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let history = try await WorkoutHistory.load(from: data)
        #expect(WorkoutText.kindSource(.init(.gym, .place), place: "Hala Próbna") == "Rodzaj z miejsca „Hala Próbna”.")
        #expect(WorkoutText.kindSource(.init(.gym, .place)) == "Rodzaj z miejsca, w którym był telefon.")
        #expect(WorkoutText.kindSource(.init(.bjj, .manual), place: "Hala Próbna") == "Rodzaj wybrany ręcznie.")
        #expect(WorkoutText.kindSource(.init(.gym, .hour), place: "Hala Próbna") == "Rodzaj z godziny treningu.")
        #expect(WorkoutText.kindSource(.init(nil, .manual)) == "Tak ustawiono ręcznie.")
        #expect(WorkoutText.kindSource(nil).hasPrefix("Wybierz rodzaj albo dodaj miejsce."))
        #expect(WorkoutKind?.some(.gym).title(at: "Hala Próbna") == "Siłownia · Hala Próbna")
        #expect(WorkoutKind?.some(.gym).title(at: "Siłownia") == "Siłownia")
        #expect(WorkoutKind?.none.title(at: nil) == "Bez rodzaju")

        let atPlace = try #require(history.entries.first { $0.kind?.source == .place })
        let byHour = try #require(history.entries.first { $0.kind?.source == .hour })
        #expect(await byHour.placeName(in: data) == "Hala Próbna")
        #expect(await atPlace.placeName(in: data) != nil)
        let unnamed = try #require(history.entries.first { $0.kind == nil })
        for (entry, place) in [
            (atPlace, "Klub"), (atPlace, "Wymyślona 22, 00-000 Bardzo Długa Nazwa Miasta"), (byHour, nil),
            (unnamed, nil),
        ] as [(WorkoutEntry, String?)] {
            expectFits(
                WorkoutHeader(entry: entry, place: place, setKind: { _ in }, setCompany: { _ in }, changeTime: {}),
                place ?? "no kind")
        }
        #expect(WorkoutText.listHint(unnamed: 2).hasPrefix("2 treningi bez rodzaju. "))
        #expect(!WorkoutText.listHint(unnamed: 0).contains("bez rodzaju"))
    }

    @Test func savedWorkoutsFit() async throws {
        for scenario in DemoScenario.recentCases {
            let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
            let history = try await WorkoutHistory.load(from: data)
            expectFits(WorkoutList(history: history, now: data.now), "list \(scenario)")
            if let newest = history.entries.first {
                expectFits(
                    WorkoutSummaryCard(
                        entries: history.entries, period: CalendarPeriod(.month, containing: newest.day),
                        choice: .constant(nil), company: .constant(.partner)), "summary \(scenario)")
            }
            for entry in history.entries.prefix(3) {
                let record = try await WorkoutRecord.load(entry, from: data.database)
                #expect(record.hasHeartRate && record.figures?.zones != nil)
                // What the strap did not measure is not filled in.
                // The effect of a training in pieces is not known.
                let known = entry.strap.count > 1 ? 2 : 3
                #expect(WorkoutRecordView(entry: entry, record: record).facts.count >= known)
                expectFits(WorkoutRecordView(entry: entry, record: record), "\(scenario)")
                expectFits(
                    WorkoutHeader(entry: entry, setKind: { _ in }, setCompany: { _ in }, changeTime: {}),
                    "header \(scenario)")
            }
        }
        let empty = StoredPhoneWorkout(
            workout: PhoneWorkout(startTime: start, utcOffset: 0, maximumHeartRate: nil, endTime: start + 60),
            endTime: start + 60, averageHeartRate: nil)
        let entry = WorkoutEntry(phone: empty)
        let record = try await WorkoutRecord.load(entry, from: HelioDatabase())
        #expect(!record.hasHeartRate)
        expectFits(WorkoutRecordView(entry: entry, record: record), "no readings")
        expectFits(
            WorkoutList(history: WorkoutHistory(phone: [empty], strap: StoredTrainings([])), now: .now), "no readings")
    }

    @Test(arguments: DemoScenario.recentCases) func wholeScreen(_ scenario: DemoScenario) async throws {
        let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // Longer than the empty screen: the workouts were loaded and laid out.
        let hasWorkouts = try await WorkoutHistory.load(from: data).entries.count > 8
        for (size, frame) in [
            (DynamicTypeSize.large, CGSize(width: 440, height: 956)), (.accessibility5, .init(width: 375, height: 667)),
        ] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: frame)
            window.rootViewController = UIHostingController(
                rootView: WorkoutScreen().environment(\.appData, data).environment(strap).dynamicTypeSize(size))
            window.isHidden = false
            var scroll: UIScrollView?
            for _ in 0..<(hasWorkouts ? 200 : 20) {
                try await Task.sleep(for: .milliseconds(25))
                window.layoutIfNeeded()
                scroll = window.scrollViews.max { $0.contentSize.height < $1.contentSize.height }
                if hasWorkouts, (scroll?.contentSize.height ?? 0) > frame.height { break }
            }
            let main = try #require(scroll, "\(scenario) \(size)")
            #expect(main.contentSize.width <= frame.width + 0.5, "\(scenario) \(size)")
            if hasWorkouts { #expect(main.contentSize.height > frame.height, "\(scenario) \(size)") }
            window.isHidden = true
        }
    }

    /// The pinned buttons and the running workout together, then paused.
    @Test func wholeScreenDuringAWorkout() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        let recorder = WorkoutRecorder.recorder(for: data, strap: strap)
        await recorder.start()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for size in Self.sizes {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
            window.rootViewController = UIHostingController(
                rootView: WorkoutScreen(recorder: recorder).environment(\.appData, data).environment(strap)
                    .dynamicTypeSize(size))
            window.isHidden = false
            for _ in 0..<2 {
                try await Task.sleep(for: .milliseconds(300))
                window.layoutIfNeeded()
                let main = try #require(window.scrollViews.max { $0.contentSize.height < $1.contentSize.height })
                #expect(main.contentSize.width <= 375.5, "\(size)")
                // The whole workout is there: heart rate, zones and the summary, not only a part of it.
                #expect(main.contentSize.height > 600, "\(size)")
                // The buttons leave room for the numbers.
                #expect(main.adjustedContentInset.bottom < 667 / 2, "\(size)")
                await recorder.pause()
            }
            await recorder.resume()
            window.isHidden = true
        }
        await recorder.discard()
    }

    /// The sample workout runs through the recorder the screen uses.
    @Test func theSampleWorkoutRecords() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let strap = try #require(await StrapModel.demo(data))
        let recorder = WorkoutRecorder.recorder(for: data, strap: strap)
        #expect(recorder !== WorkoutRecorder.shared)
        await recorder.start()
        #expect(await eventually { (recorder.recording?.heartRate.count ?? 0) >= 2 })
        #expect(recorder.beatsPerMinute != nil && recorder.maximum != nil)
        let saved = try #require(await recorder.finish())
        let history = try await WorkoutHistory.load(from: data)
        #expect(history.entries.first?.id == WorkoutEntry.ID(isPhone: true, start: saved))
    }
}

extension UIView {
    fileprivate var scrollViews: [UIScrollView] {
        ([self as? UIScrollView].compactMap(\.self)) + subviews.flatMap(\.scrollViews)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkoutPeriodTests {
    private let timeZone = TimeZone(identifier: "Europe/Warsaw")!
    /// Monday, 28 December 2026, 00:00 in Warsaw.
    private static let monday = 1_798_412_400

    private func save(_ database: HelioDatabase, at start: Int, seconds: Int, calories: Int?) async throws {
        try await database.save(
            .success(
                StrapWorkout(
                    summary: WorkoutSummary(
                        startTime: start, utcOffset: 3600, sportType: 52, sportSubtype: nil, totalSeconds: seconds,
                        exerciseSeconds: seconds, calories: calories, averageHeartRate: 130, maximumHeartRate: 160,
                        minimumHeartRate: nil, aerobicTrainingEffect: 2.5, anaerobicTrainingEffect: nil,
                        trainingLoad: nil, vo2Max: nil, steps: nil),
                    detail: nil, detailRetryCursor: nil)),
            nextCursor: start + seconds)
    }

    /// The week over the turn of the year: what started before it stays out, what runs past midnight stays on the day
    /// it started, and deleted or hidden records are in no sum.
    @Test(.language(.polish)) func sumsAreOfThePeriodOnly() async throws {
        let data = try AppData.empty()
        let database = data.database
        let start = Self.monday
        try await save(database, at: start - 1800, seconds: 3600, calories: 100)  // Sunday 23:30.
        try await save(database, at: start + 6 * 86_400 + 23 * 3600 + 1800, seconds: 3600, calories: 200)
        try await save(database, at: start + 2 * 86_400, seconds: 1800, calories: nil)
        try await save(database, at: start + 3 * 86_400, seconds: 1800, calories: 400)  // Deleted below.
        try await save(database, at: start + 4 * 86_400, seconds: 300, calories: 50)  // Too short.
        try await database.deleteWorkout(strap: [start + 3 * 86_400])

        let week = CalendarPeriod(.week, containing: DayNumber(year: 2026, month: 12, day: 28))
        let history = try await WorkoutHistory.load(from: data, days: week.days, timeZone: timeZone)
        let totals = WorkoutTotals(history.entries)
        #expect(totals.count == 2)
        #expect(totals.seconds == 5400)
        #expect(totals.calories == 200)
        #expect(totals.counted == 1)
        #expect(history.hiddenCount == 1)
        #expect(totals.notes == ["Kalorie z 1 z 2 treningów; reszta ich nie ma."])
        #expect(WorkoutBar.bars(history.entries, in: week).map(\.slot) == [2, 6])
        #expect(WorkoutTotals([]).energy == nil)
    }

    @Test(.language(.polish)) func titlesOfPeriods() {
        let today = DayNumber(year: 2026, month: 12, day: 16)
        #expect(PeriodText.title(CalendarPeriod(.week, containing: today), today: today) == "14–20 grudnia")
        #expect(PeriodText.title(CalendarPeriod(.month, containing: today), today: today) == "Grudzień 2026")
        #expect(
            PeriodText.title(CalendarPeriod(.week, containing: today + 16), today: today)
                == "28 grudnia 2026 – 3 stycznia 2027")
    }
}
