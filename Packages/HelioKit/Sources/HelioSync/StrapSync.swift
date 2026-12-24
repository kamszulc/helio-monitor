import Foundation
import HelioProtocol
import HelioStore

public enum SyncError: Error, Equatable, Sendable {
    /// `StrapSync` runs once at a time.
    case alreadyRunning
}

/// Copies new history from the strap to the database, type after type. Nothing is ever deleted from the strap.
///
/// Every chunk is stored together with its cursor, so a sync that was cancelled or lost its link loses nothing:
/// the next `run` goes on after the last stored chunk. That makes it fit for `StrapConnector.run`, which starts
/// its work again with a new session.
///
/// To stop, cancel the task that called `run` and wait for it, also before `HelioDatabase.eraseAllData()`.
public actor StrapSync {
    /// Activity first, because every screen needs it; then what a night's results need (unstrap docs/protocol/02
    /// §5.1). How long the strap keeps each type is in docs/en/ARCHITECTURE.md; the shortest is 3 days. Workout
    /// details are read with their summaries.
    static let order: [HistoryType] = [
        .activity, .sleep, .hrvRMSSD, .restingHeartRateRealtime, .restingHeartRate, .spo2Single, .spo2Sleep,
        .stressAllDay, .stressSingle, .sleepBreathRate, .skinTemperature, .secondHeartRateV2, .secondHeartRate,
        .activityExtended, .hrvSDNN, .pai, .workoutSummary, .workoutEffect, .recoveryHeartRate, .dailyMaxHeartRate,
    ]
    /// How far back a type without a cursor is read. More than the strap was ever seen to keep, almost a year of HRV SDNN.
    static let firstSyncDays = 400
    /// Types with records from before the 60 days that older versions of the app asked for.
    /// A phone that already has a cursor asks for them once more, from `firstSyncDays` back.
    static let deepTypes: Set<HistoryType> = [.restingHeartRate, .hrvSDNN]
    /// A cursor further in the future than this comes from a wrong date and would hide all new data.
    static let cursorTolerance = 2 * 86_400

    private let database: HelioDatabase
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    /// Gets types and errors; never records or key material.
    private let log: @Sendable (String) -> Void
    private var isRunning = false
    /// Workout records passed over in the current type.
    private var unreadableCount = 0
    /// Time of the first record of the current type in this sync.
    private var oldestRead: Int?

    /// - Parameters:
    ///   - clock: For timeouts.
    ///   - now: The time given to the strap and the end of what is read.
    public init(
        database: HelioDatabase, clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { .now }, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.database = database
        self.clock = clock
        self.now = now
        self.log = log
    }

    /// Sets the strap's clock, reads everything newer than the cursors, then works out the daily results.
    ///
    /// A type that fails does not stop the others; it is in the report. Throws only when nothing more can be
    /// read: the link is gone, the task was cancelled, or the strap offers no history at all. The records read until
    /// then are stored, but `HelioDatabase.updateDailyResults` was not called.
    ///
    /// - Parameter timeZone: One for the whole run, also when the phone's changes meanwhile. Cursors are UTC, so
    ///   the next run may use another one.
    @discardableResult
    public func run(
        with session: StrapSession, timeZone: TimeZone = .current,
        onProgress: @escaping @Sendable (SyncProgress) -> Void = { _ in }
    ) async throws -> SyncReport {
        guard !isRunning else { throw SyncError.alreadyRunning }
        isRunning = true
        defer { isRunning = false }

        let isStrapClockSet = try await setClock(of: session, timeZone: timeZone)
        let client = HistoryClient(session: session, clock: clock, log: log)
        let offered = try await offeredTypes(client)
        let types = Self.order.filter { offered?.contains($0) ?? true }
        if let offered { try await database.markNotOffered(Self.order.filter { !offered.contains($0) }) }
        var outcomes: [HistoryType: SyncReport.Outcome] = [:]
        for (index, type) in types.enumerated() {
            // Both types carry the same samples; the newer one is compressed.
            if type == .secondHeartRate {
                if offered?.contains(.secondHeartRateV2) == true { continue }
                if case .done = outcomes[.secondHeartRateV2] { continue }
            }
            do {
                outcomes[type] = try await read(type, with: client, timeZone: timeZone) { fraction in
                    onProgress(
                        SyncProgress(
                            type: type, finishedTypes: index, typeCount: types.count, typeFraction: fraction))
                }
            } catch {
                let failure = try await failure(from: error, session: session)
                log("sync \(type.rawValue): \(failure)")
                outcomes[type] = .failed(failure)
            }
        }
        let report = SyncReport(outcomes: outcomes, isStrapClockSet: isStrapClockSet)
        await updateResults(timeZone: timeZone)
        try Task.checkCancellation()
        if report.isComplete { try await database.markSynced(.wholeSync, at: now()) }
        onProgress(
            SyncProgress(type: nil, finishedTypes: types.count, typeCount: types.count, typeFraction: 0))
        return report
    }

    /// A failure costs only the results; the records are stored and the next update tries again.
    private func updateResults(timeZone: TimeZone) async {
        do {
            try await database.updateDailyResults(now: now(), timeZone: timeZone)
        } catch {
            log("sync: no daily results: \(Swift.type(of: error))")
        }
        do {
            try await database.updateKinds(now: now())
        } catch {
            log("sync: no kinds of trainings: \(Swift.type(of: error))")
        }
    }

    // MARK: - Before the history

    /// The strap dates its records with this clock. When it refuses, its history is still worth reading.
    private func setClock(of session: StrapSession, timeZone: TimeZone) async throws -> Bool {
        do {
            try await session.setTime(now(), timeZone: timeZone)
            return true
        } catch {
            log("sync: could not set the time: \(try await failure(from: error, session: session))")
            return false
        }
    }

    /// Nil when the strap does not say; then every type is tried.
    private func offeredTypes(_ client: HistoryClient) async throws -> Set<HistoryType>? {
        do {
            let types = try await client.queryVersion().supportedTypes
            return types?.isEmpty == false ? types : nil
        } catch let error as HistoryError {
            try Task.checkCancellation()
            log("sync: no list of types: \(error)")
            return nil
        }
    }

    /// What `error` means for one step, or throws when there is no point in going on.
    private func failure(from error: any Error, session: StrapSession) async throws -> SyncFailure {
        try Task.checkCancellation()
        switch error {
        case let error as HistoryError: return .history(error)
        case let reason as UnreadableHistory.Reason: return .unreadable(reason)
        default:
            // A lost link can come as any error of the transport.
            guard await session.isReady else { throw error }
            if let error = error as? StrapError { return .strap(error) }
            log("sync: \(Swift.type(of: error))")
            return .other
        }
    }

    // MARK: - One type

    private func read(
        _ type: HistoryType, with client: HistoryClient, timeZone: TimeZone,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> SyncReport.Outcome {
        let (start, isFirst) = try await startingPoint(of: type, timeZone: timeZone)
        onProgress(0)
        oldestRead = nil
        unreadableCount = 0
        let result: HistoryResult
        if type == .workoutSummary {
            try await retryMissingDetails(with: client, timeZone: timeZone)
            result = try await client.fetchWorkouts(since: start, timeZone: timeZone) { workout, next in
                try await self.save(workout, nextCursor: next)
                onProgress(await self.fraction(at: next, reading: (try? workout.get())?.summary.startTime ?? next))
            }
        } else {
            result = try await client.fetch(type, since: start, timeZone: timeZone) { chunk in
                let next = try await self.save(chunk, timeZone: timeZone)
                if let next {
                    onProgress(await self.fraction(at: next, reading: chunk.firstRecordTime.epochSeconds))
                }
                return next
            }
        }
        try await database.markSynced(type, at: now())
        if Self.deepTypes.contains(type), !isFirst { try await readPast(of: type, with: client, timeZone: timeZone) }
        return .done(chunks: result.chunkCount, unreadable: unreadableCount)
    }

    /// How much of the current type is read, by time. Counted from its oldest record: the strap keeps most types for a
    /// much shorter time than it is asked for.
    private func fraction(at cursor: Int, reading time: Int) -> Double {
        let oldest = oldestRead ?? time
        oldestRead = oldest
        return min(max(Double(cursor - oldest) / Double(max(Int(now().timeIntervalSince1970) - oldest, 1)), 0), 1)
    }

    /// Once: what the strap kept from before the first sync of this phone. New data is already stored, and the cursor
    /// never moves back, so nothing here can hold it up. When the strap refuses, the next sync asks again. A read
    /// that was cut off begins again from the start: it is short, and saving the same records twice changes nothing.
    private func readPast(of type: HistoryType, with client: HistoryClient, timeZone: TimeZone) async throws {
        guard try await database.syncStates()[type]?.isPastRead != true else { return }
        do {
            let result = try await client.fetch(type, since: beginning(timeZone), timeZone: timeZone) { chunk in
                try await self.save(chunk, timeZone: timeZone)
            }
            log("sync \(type.rawValue): older history read, \(result.chunkCount) chunks")
        } catch let error as HistoryError {
            log("sync \(type.rawValue): older history not read: \(error)")
            return
        } catch is UnreadableHistory.Reason {
            // The bytes are kept. The strap would only send the same ones again.
            log("sync \(type.rawValue): older history is not readable")
        }
        try await database.markPastRead(type)
    }

    /// Where to read from, and whether that is the beginning.
    private func startingPoint(of type: HistoryType, timeZone: TimeZone) async throws -> (time: Int, isFirst: Bool) {
        if let cursor = try await database.syncStates()[type]?.cursor {
            if cursor <= Int(now().timeIntervalSince1970) + Self.cursorTolerance { return (cursor, false) }
            log("sync \(type.rawValue): the cursor is in the future, starting over")
            try await database.resetCursor(of: type)
        }
        // From here the cursor only moves on, so whatever interrupts this read, nothing older is left behind.
        if Self.deepTypes.contains(type) { try await database.markPastRead(type) }
        return (beginning(timeZone), true)
    }

    private func beginning(_ timeZone: TimeZone) -> Int {
        // From midnight, so that the oldest day is whole.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now())
        let first = calendar.date(byAdding: .day, value: -Self.firstSyncDays, to: today) ?? today
        return Int(first.timeIntervalSince1970)
    }

    /// Returns the cursor after the chunk.
    private func save(_ chunk: HistoryChunk, timeZone: TimeZone) async throws -> Int? {
        switch chunk.type {
        case .workoutEffect, .recoveryHeartRate:
            do {
                return try await saveWorkoutRecords(chunk, timeZone: timeZone)
            } catch is WorkoutParseError {
                unreadableCount += 1
                try await database.moveCursor(of: chunk.type, to: chunk.cursorAfterWorkout)
                return chunk.cursorAfterWorkout
            }
        default:
            let parsed = HealthParser.parse(chunk, timeZone: timeZone, now: now())
            try await database.save(parsed, from: chunk, timeZone: timeZone)
            // The cursor stays, so an app that understands this data can ask for it again.
            if case .unreadable(let unreadable) = parsed.records { throw unreadable.reason }
            return parsed.nextCursor
        }
    }

    private func saveWorkoutRecords(_ chunk: HistoryChunk, timeZone: TimeZone) async throws -> Int {
        if chunk.type == .workoutEffect {
            let next = chunk.cursorAfterWorkout
            try await database.save(WorkoutEffect(chunk), nextCursor: next, timeZone: timeZone)
            return next
        }
        let (records, next) = try WorkoutRecovery.parse(chunk)
        try await database.save(records, nextCursor: next, timeZone: timeZone)
        return next
    }

    private func save(_ workout: Result<StrapWorkout, WorkoutParseError>, nextCursor: Int) async throws {
        if case .failure = workout { unreadableCount += 1 }
        try await database.save(workout, nextCursor: nextCursor)
    }

    /// Details that an earlier sync could not get. One that fails again waits for the next sync.
    private func retryMissingDetails(with client: HistoryClient, timeZone: TimeZone) async throws {
        for missing in try await database.missingWorkoutDetails() {
            do {
                let detail = try await client.fetchWorkoutDetail(
                    ofWorkoutStartingAt: missing.workoutStartTime, totalSeconds: missing.totalSeconds,
                    since: missing.cursor, timeZone: timeZone)
                try await database.saveDetail(detail, ofWorkoutStartingAt: missing.workoutStartTime)
            } catch let error as HistoryError {
                log("sync: a workout still has no detail: \(error)")
            }
        }
    }
}
