import Foundation
import HelioProtocol
import Testing

@testable import HelioStore

struct WorkoutStoreTests {
    private let start = midnight + 36_000

    @Test func failureMovesOnlyTheCursor() async throws {
        let database = try HelioDatabase()
        try await database.save(.failure(.noSportType), nextCursor: start + 1)
        #expect(try await database.cursor(.workoutSummary) == start + 1)
        #expect(try await database.workouts(in: day...day).isEmpty)
    }

    @Test func missingDetailIsFilledInLaterAndThenKept() async throws {
        let database = try HelioDatabase()
        try await database.save(.success(workout(retry: 77)), nextCursor: start + 1)
        #expect(
            try await database.missingWorkoutDetails() == [
                MissingWorkoutDetail(workoutStartTime: start, totalSeconds: 1800, cursor: 77)
            ])
        #expect(try await database.workouts(in: day...day).first?.hasDetail == false)

        try await database.saveDetail(detail(), ofWorkoutStartingAt: start)
        try await database.save(.success(workout(retry: 77)), nextCursor: start + 1)
        #expect(try await database.missingWorkoutDetails().isEmpty)
        #expect(try await database.workoutDetail(startingAt: start) == detail())
    }

    @Test func detailTheStrapDoesNotHaveIsNotAskedForAgain() async throws {
        let database = try HelioDatabase()
        try await database.save(.success(workout(retry: 77)), nextCursor: start + 1)
        try await database.saveDetail(nil, ofWorkoutStartingAt: start)
        #expect(try await database.missingWorkoutDetails().isEmpty)
        #expect(try await database.workoutDetail(startingAt: start) == nil)
    }

    @Test func effectAndRecoveryFindTheirWorkout() async throws {
        let database = try HelioDatabase()
        let second = start + 3000
        try await database.save(.success(workout(detail: detail())), nextCursor: start + 1)
        try await database.save(.success(workout(at: second)), nextCursor: second + 1)
        try await database.save(.success(workout(at: start - 20_000)), nextCursor: second + 1)
        try await database.save(effect(endingAt: start + 1850), nextCursor: 1, timeZone: warsaw)
        try await database.save(effect(endingAt: second + 1790), nextCursor: 1, timeZone: warsaw)
        let recovery = WorkoutRecovery(workoutStartTime: start, heartRate: [140, nil, 120])
        try await database.save([recovery], nextCursor: 1, timeZone: warsaw)

        let workouts = try await database.workouts(in: day...day)
        #expect(workouts.map(\.summary.startTime) == [start - 20_000, start, second])
        #expect(workouts.map(\.effect) == [nil, effect(endingAt: start + 1850), effect(endingAt: second + 1790)])
        #expect(workouts.map(\.endTime) == [start - 20_000 + 1800, start + 1850, second + 1790])
        #expect(workouts.map(\.recovery) == [nil, recovery, nil])
        #expect(workouts.map(\.hasDetail) == [false, true, false])
    }

    @Test func lengthThatIsNotKnownStaysUnknown() async throws {
        let database = try HelioDatabase()
        try await database.save(.success(workout(seconds: nil)), nextCursor: start + 1)
        let stored = try #require(try await database.workouts(in: day...day).first)
        #expect(stored.endTime == nil)
        #expect(stored.summary == workout(seconds: nil).summary)
    }
}
