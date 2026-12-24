import Foundation

extension HistoryClient {
    /// Fetches the workouts that started at `cursor` or later, each summary with its detail, oldest first.
    ///
    /// `onWorkout` stores a workout together with the cursor for the next one. A summary that cannot be read comes
    /// as a failure with a cursor too, so it does not hold back later workouts. A lost link or an error thrown by
    /// `onWorkout` ends the fetch; the last cursor handed over is then the place to resume from.
    @discardableResult
    public func fetchWorkouts(
        since cursor: Int, timeZone: TimeZone = .current,
        onWorkout: @escaping @Sendable (Result<StrapWorkout, WorkoutParseError>, _ nextCursor: Int) async throws -> Void
    ) async throws -> HistoryResult {
        let position = WorkoutCursor(cursor)
        return try await fetch(.workoutSummary, since: cursor, timeZone: timeZone) { chunk in
            let next = chunk.cursorAfterWorkout
            let summary: WorkoutSummary
            do {
                summary = try WorkoutSummary(chunk)
            } catch let error as WorkoutParseError {
                try await onWorkout(.failure(error), next)
                await position.move(to: next)
                return next
            }
            // The strap finds a detail by the cursor of its summary, not by the workout's own time.
            let workout = try await self.addDetail(to: summary, since: position.value, timeZone: timeZone)
            try await onWorkout(.success(workout), next)
            await position.move(to: next)
            return next
        }
    }

    private func addDetail(
        to summary: WorkoutSummary, since cursor: Int, timeZone: TimeZone
    ) async throws -> StrapWorkout {
        do {
            let detail = try await fetchWorkoutDetail(
                ofWorkoutStartingAt: summary.startTime, totalSeconds: summary.totalSeconds, since: cursor,
                timeZone: timeZone)
            return StrapWorkout(summary: summary, detail: detail, detailRetryCursor: nil)
        } catch let error as HistoryError where error != .alreadyFetching {
            return StrapWorkout(summary: summary, detail: nil, detailRetryCursor: cursor)
        }
    }

    /// The detail of one workout, nil when the strap has none that can be read. `cursor` is the one its summary
    /// was asked for with, see `StrapWorkout.detailRetryCursor`.
    public func fetchWorkoutDetail(
        ofWorkoutStartingAt startTime: Int, totalSeconds: Int?, since cursor: Int, timeZone: TimeZone = .current
    ) async throws -> WorkoutDetail? {
        let chunk = try await fetchChunk(.workoutDetail, since: cursor, timeZone: timeZone)
        // When this workout has no detail, the strap may offer the one of a later workout.
        guard let chunk, chunk.firstRecordTime.epochSeconds <= startTime + (totalSeconds ?? 0) else { return nil }
        return try? WorkoutDetail(chunk)
    }
}

/// The cursor the current summary was asked for with.
private actor WorkoutCursor {
    private(set) var value: Int
    init(_ value: Int) { self.value = value }
    func move(to next: Int) { value = next }
}
