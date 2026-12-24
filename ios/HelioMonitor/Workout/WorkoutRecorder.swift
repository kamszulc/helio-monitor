import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import Observation
import UIKit

/// Records a workout from the live heart rate, with or without a screen.
///
/// Every reading is stored at once, so ending the app costs nothing that was already measured. A lost link leaves a
/// gap: the clock goes on, and the recorder listens again as soon as the strap is back.
@MainActor @Observable
final class WorkoutRecorder {
    enum Failure: Equatable {
        case start, save, finish

        var message: String {
            switch self {
            case .start: localized(.Workout.failureStart)
            case .save: localized(.Workout.failureSave)
            case .finish: localized(.Workout.failureFinish)
            }
        }
    }

    /// Follows the real strap for as long as the app runs.
    static let shared = WorkoutRecorder(
        feed: StrapService.shared, database: { StrapService.shared.database },
        kindHere: { await PlacesModel.shared.kindHere() })
    /// A number older than this is not live anymore.
    static let freshness: TimeInterval = 10
    /// After the app was ended for longer than this, the workout ends at its last reading.
    static let longestAbsence = 30 * 60

    /// Nil when nothing is recorded.
    private(set) var recording: WorkoutRecording?
    /// What it is, as far as anyone said. Nil also when nothing is recorded.
    private(set) var kind: WorkoutKindLabel?
    /// Zones of the current workout are counted with it from start to end.
    private(set) var maximum: MaximumHeartRate?
    /// The newest reading, also during a pause.
    private(set) var lastSample: HeartRateSample?
    /// Starting or ending.
    private(set) var isBusy = false
    private(set) var failure: Failure?

    private let feed: any WorkoutFeed
    private let database: () -> HelioDatabase?
    private let now: () -> Date
    /// What the user trains where the phone is. Nil: nobody looks.
    private let kindHere: (() async -> WorkoutKind?)?
    private let retryPause: Duration
    /// A connected strap that says nothing for this long is asked again.
    private let silence: Duration
    /// The row of the current workout.
    @ObservationIgnored private var row: PhoneWorkout?
    @ObservationIgnored private var unsaved: [PhoneWorkout.HeartRate] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var lastArrival = ContinuousClock.now

    init(
        feed: any WorkoutFeed, database: @escaping () -> HelioDatabase?, retryPause: Duration = .seconds(2),
        silence: Duration = .seconds(30), now: @escaping () -> Date = { .now },
        kindHere: (() async -> WorkoutKind?)? = nil
    ) {
        self.feed = feed
        self.database = database
        self.retryPause = retryPause
        self.silence = silence
        self.now = now
        self.kindHere = kindHere
    }

    isolated deinit { listener?.cancel() }

    /// The shared one for the real data, one of its own for sample data.
    static func recorder(for data: AppData, strap: StrapModel) -> WorkoutRecorder {
        if data.demo == nil, data.database === StrapService.shared.database { return shared }
        let feed: any WorkoutFeed = data.demo.map { DemoWorkoutFeed(data, demo: $0) } ?? strap
        return WorkoutRecorder(feed: feed, database: { data.database }, now: { data.now })
    }

    // MARK: - What the screen shows

    var isConnected: Bool { feed.isConnected }

    /// Nil when there is no current reading.
    var beatsPerMinute: Int? {
        guard let lastSample, abs(now().timeIntervalSince(lastSample.date)) < Self.freshness else { return nil }
        return lastSample.bpm
    }

    var time: Int { Int(now().timeIntervalSince1970) }

    // MARK: - The course of a workout

    /// - Parameter kind: Chosen by the user. Nil when it was not.
    func start(kind: WorkoutKind? = nil, timeZone: TimeZone = .current) async {
        await restore()
        guard recording == nil, !isBusy, let database = database() else { return }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        let time = time
        do {
            let maximum = try await database.maximumHeartRate(on: CalendarDay(epochSeconds: time, timeZone: timeZone))
            let row = PhoneWorkout(
                startTime: time, utcOffset: timeZone.secondsFromGMT(for: now()), maximumHeartRate: maximum?.value)
            try await database.startPhoneWorkout(row)
            begin(row, WorkoutRecording(start: time), maximum: maximum)
            if let kind { await setKind(kind) }
        } catch {
            failure = .start
            return
        }
        Task {
            let level = await feed.batteryLevel()
            guard row?.startTime == time, !isBusy, let level else { return }
            row?.batteryAtStart = level
            await saveRow()
        }
        guard let kindHere else { return }
        Task {
            guard let kind = await kindHere(), row?.startTime == time else { return }
            await setKind(kind, source: .place)
        }
    }

    /// Says what the current workout is. The most certain source counts, also after a later call.
    func setKind(_ kind: WorkoutKind?, source: WorkoutKindLabel.Source = .manual) async {
        guard let start = row?.startTime, let database = database() else { return }
        do {
            try await database.setKind(kind, source: source, of: .phone(start))
            let labels = try await database.labels(ofPhoneWorkoutAt: start)
            if row?.startTime == start { self.kind = .best(labels) }
        } catch {
            failure = .save
        }
    }

    func pause() async {
        guard !isBusy else { return }
        recording?.pause(at: time)
        await saveRow()
    }

    func resume() async {
        guard !isBusy else { return }
        recording?.resume(at: time)
        await saveRow()
    }

    /// Returns the start of the saved workout, nil when it could not be saved.
    func finish() async -> Int? {
        guard let recording, var row, !isBusy, let database = database() else { return nil }
        isBusy = true
        defer { isBusy = false }
        let end = recording.end(at: time)
        let background = BackgroundTime("workout-end")
        defer { background.end() }
        let battery = Task { await feed.batteryLevel() }
        failure = nil
        await saving?.value
        do {
            guard try await save(to: database) else {
                clear()
                return nil
            }
            row.endTime = end
            row.pauses = recording.pauses
            row.pausedSince = nil
            row.batteryAtEnd = await battery.value
            guard try await database.updatePhoneWorkout(row) else {
                clear()
                return nil
            }
        } catch {
            failure = .finish
            return nil
        }
        clear()
        try? await database.updateDailyResults(now: now())
        try? await database.updateKinds(now: now())
        // The strap keeps the effect of only its last workout, so it is read before the next one.
        await feed.requestSync()
        return row.startTime
    }

    /// Ends the workout and keeps nothing of it.
    func discard() async {
        guard let row, !isBusy, let database = database() else { return }
        isBusy = true
        defer { isBusy = false }
        await saving?.value
        do {
            try await database.deletePhoneWorkout(startingAt: row.startTime)
            clear()
        } catch {
            failure = .finish
        }
    }

    /// Goes on with a workout the app was ended in, or ends it when that was long ago.
    func restore() async {
        guard !isBusy, let database = database() else { return }
        isBusy = true
        defer { isBusy = false }
        guard let rows = try? await database.unfinishedPhoneWorkouts() else { return }
        if let row {
            // All data was deleted under it.
            if !rows.contains(where: { $0.startTime == row.startTime }) { clear() }
            return
        }
        var hasEnded = false
        for (index, row) in rows.enumerated() {
            guard let readings = try? await database.phoneWorkoutHeartRate(startingAt: row.startTime) else { continue }
            let recording = WorkoutRecording(row, heartRate: readings)
            if index == 0, time - recording.lastSign <= Self.longestAbsence {
                begin(row, recording, maximum: MaximumHeartRate(tested: row.maximumHeartRate))
                kind = .best((try? await database.labels(ofPhoneWorkoutAt: row.startTime)) ?? [])
            } else if readings.isEmpty {
                try? await database.deletePhoneWorkout(startingAt: row.startTime)
            } else {
                var row = row
                row.endTime = recording.lastSign
                row.pausedSince = nil
                hasEnded = (try? await database.updatePhoneWorkout(row)) ?? false || hasEnded
            }
        }
        if hasEnded {
            try? await database.updateDailyResults(now: now())
            try? await database.updateKinds(now: now())
        }
    }

    private func begin(_ row: PhoneWorkout, _ recording: WorkoutRecording, maximum: MaximumHeartRate?) {
        self.row = row
        self.maximum = maximum
        self.recording = recording
        lastSample = nil
        listen()
    }

    private func clear() {
        listener?.cancel()
        listener = nil
        recording = nil
        kind = nil
        maximum = nil
        row = nil
        lastSample = nil
        unsaved = []
        failure = nil
    }

    // MARK: - Listening

    /// Holds the recorder only weakly, so one that nobody needs anymore stops.
    private func listen() {
        listener?.cancel()
        let owner = Owner(recorder: self)
        listener = Task { [feed, retryPause, silence] in
            while !Task.isCancelled {
                for await isConnected in Observations({ feed.isConnected }) where isConnected { break }
                guard !Task.isCancelled else { return }
                if let stream = await feed.liveHeartRate() { await Self.read(stream, into: owner, silence: silence) }
                guard owner.recorder != nil else { return }
                try? await Task.sleep(for: retryPause)
            }
        }
    }

    @MainActor private final class Owner {
        weak var recorder: WorkoutRecorder?
        init(recorder: WorkoutRecorder) { self.recorder = recorder }
    }

    /// Until the stream ends or falls silent.
    private static func read(
        _ stream: AsyncThrowingStream<HeartRateSample, any Error>, into owner: Owner, silence: Duration
    ) async {
        owner.recorder?.lastArrival = .now
        let reading = Task {
            do {
                for try await sample in stream {
                    guard let recorder = owner.recorder else { return }
                    recorder.receive(sample)
                }
            } catch {
                // The link was lost: a gap until it is back.
            }
        }
        let watchdog = Task {
            while let last = owner.recorder?.lastArrival, .now - last < silence {
                do { try await Task.sleep(for: silence / 3) } catch { return }
            }
            reading.cancel()
        }
        await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
        watchdog.cancel()
    }

    private func receive(_ sample: HeartRateSample) {
        lastArrival = .now
        lastSample = sample
        guard let bpm = sample.bpm, !isBusy else { return }
        let time = Int(sample.date.timeIntervalSince1970)
        guard recording?.add(Sample(time: time, value: Double(bpm))) == true else { return }
        unsaved.append(PhoneWorkout.HeartRate(time: time, bpm: bpm))
        saveReadings()
    }

    // MARK: - Saving

    /// One write at a time. Readings that come meanwhile, for example while a sync holds the database, go together
    /// into the next one; after an error the next reading tries again.
    private func saveReadings() {
        guard saving == nil, let database = database() else { return }
        saving = Task {
            let background = BackgroundTime("workout")
            defer { background.end() }
            do {
                if try await !save(to: database) { clear() }
                if failure == .save { failure = nil }
            } catch {
                failure = .save
            }
            saving = nil
        }
    }

    /// False when the workout is gone, because all data was deleted.
    private func save(to database: HelioDatabase) async throws -> Bool {
        while !unsaved.isEmpty, let row {
            let batch = unsaved
            guard try await database.addHeartRate(batch, toPhoneWorkoutAt: row.startTime) else { return false }
            unsaved.removeFirst(min(batch.count, unsaved.count))
        }
        return true
    }

    /// Pauses and the battery.
    private func saveRow() async {
        guard let recording, let database = database() else { return }
        row?.pauses = recording.pauses
        row?.pausedSince = recording.pausedSince
        guard let row else { return }
        do {
            if try await !database.updatePhoneWorkout(row) { clear() }
        } catch {
            failure = .save
        }
    }
}

/// Keeps iOS from suspending the app in the middle of a write.
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
