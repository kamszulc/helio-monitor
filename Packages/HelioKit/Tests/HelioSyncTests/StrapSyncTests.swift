import Foundation
import HelioTestSupport
import Testing
import os

@testable import HelioProtocol
@testable import HelioStore
@testable import HelioSync

@Suite(.timeLimit(.minutes(2))) struct StrapSyncTests {
    private static let historyEndpoint: UInt16 = 0x004B

    private func everything() async throws -> Setup { try await Setup(syntheticHistory()) }

    // MARK: Whole sync

    @Test func readsEveryTypeInOrder() async throws {
        let setup = try await everything()
        let report = try await setup.run()
        #expect(report.isComplete)
        #expect(report.isStrapClockSet)
        // Per-second heart rate comes in two forms; one is enough.
        #expect(Set(report.outcomes.keys) == Set(StrapSync.order).subtracting([.secondHeartRate]))
        #expect(report.outcomes[.activity] == .done(chunks: 5, unreadable: 0))

        var types: [HistoryType] = []
        for start in await setup.starts() where start.type != .workoutDetail && types.last != start.type {
            types.append(start.type)
        }
        #expect(types == StrapSync.order.filter { $0 != .secondHeartRate })
        #expect(types.first == .activity)

        // All tables but the profile, results, chunks nobody understood; naps are not in the data either.
        let tables = Set(try await setup.database.contents().keys)
        #expect(
            tables.isSuperset(of: [
                "activity_minute", "sync_state", "stress", "spo2", "sleep_spo2", "skin_temperature", "breath_rate",
                "hrv_rmssd", "hrv_sdnn", "resting_heart_rate", "daily_max_heart_rate", "workout", "workout_effect",
                "workout_recovery", "workout_heart_rate",
            ]))
        #expect(try await setup.database.unreadChunks().isEmpty)
        #expect(try await setup.database.records(.activity, in: start..<start + 86_400).count == 50)
        #expect(try await setup.database.workoutDetail(startingAt: workoutStart) != nil)
        #expect(try await setup.database.lastCompleteSync() == today)
        #expect(try await setup.database.syncStates()[.sleep]?.lastSuccess == today)
    }

    @Test func firstSyncReadsEverythingAndTheNextOneReadsOnlyNewData() async throws {
        let setup = try await everything()
        try await setup.run()
        let count = await setup.history.starts.count
        let firsts = Dictionary(await setup.starts().map { ($0.type, $0.since) }) { first, _ in first }
        // 2026-10-17 in Warsaw minus 400 days: midnight of 2025-09-12.
        let expected = Int(try Date("2025-09-11T22:00:00Z", strategy: .iso8601).timeIntervalSince1970)
        #expect(firsts.values.allSatisfy { $0 == expected })

        let before = try await setup.database.contents()
        let cursors = try await setup.cursors()
        let nothing = try await setup.run()
        #expect(nothing.outcomes.values.allSatisfy { $0 == .done(chunks: 0, unreadable: 0) })
        #expect(await setup.starts(after: count).allSatisfy { $0.since == cursors[$0.type] })
        #expect(try await setup.database.contents() == before)

        await setup.history.set(.activity, records: try #require(try syntheticHistory(28)[.activity]))
        let more = try await setup.run()
        #expect(more.outcomes[.activity] == .done(chunks: 1, unreadable: 0))
        #expect(more.outcomes[.sleep] == .done(chunks: 0, unreadable: 0))
        #expect(try await setup.database.records(.activity, in: start..<start + 86_400).count == 56)
    }

    @Test func typesTheStrapDoesNotOfferAreNotAskedFor() async throws {
        let records = try syntheticHistory()
        let setup = try await Setup(records.filter { [.activity, .secondHeartRate].contains($0.key) })
        let report = try await setup.run()
        #expect(report.isComplete)
        #expect(Set(report.outcomes.keys) == [.activity, .secondHeartRate])
        #expect(Set(await setup.starts().map(\.type)) == [.activity, .secondHeartRate])
    }

    /// The reminder must not wait for a type that a firmware update took away.
    @Test func aTypeTheStrapNoLongerOffersHasNoLastRead() async throws {
        let records = try syntheticHistory()
        let setup = try await Setup(records.filter { [.activity, .secondHeartRate].contains($0.key) })
        try await setup.database.moveCursor(of: .spo2Sleep, to: start)
        try await setup.database.markSynced(.spo2Sleep, at: today - 40 * 3600)
        try await setup.run()
        let states = try await setup.database.syncStates()
        #expect(states[.spo2Sleep] == SyncState(cursor: start, lastSuccess: nil))
        #expect(states[.secondHeartRate]?.lastSuccess == today)
    }

    // MARK: Interruptions

    /// The link breaks at every single message about history once: a request, a transfer, an acknowledgement.
    @Test(arguments: [UInt8(0x01), 0x02, 0x03]) func lostLinkAnywhereEndsInTheSameState(command: UInt8) async throws {
        let whole = try await everything()
        try await whole.run()
        let expected = try await whole.database.contents()
        let count = await whole.strap.received(on: Self.historyEndpoint).filter { $0.payload.first == command }.count
        #expect(count > 40)

        for index in 0..<count {
            let setup = try await everything()
            await setup.strap.inject(
                .disconnect, at: .message(endpoint: Self.historyEndpoint, command: command), skipping: index)
            // The last acknowledgement comes when everything was read already.
            if command != 0x03 || index < count - 1 {
                await #expect(throws: StrapError.self) { try await setup.run() }
                #expect(try await setup.database.lastCompleteSync() == nil)
            } else {
                _ = try? await setup.run()
            }
            #expect(try await setup.run().isComplete)
            #expect(try await setup.database.contents() == expected, "interrupted at \(index)")
        }
    }

    @Test func aFailedTypeDoesNotStopTheOthersAndIsReadNextTime() async throws {
        let whole = try await everything()
        try await whole.run()
        let expected = try await whole.database.contents()
        let starts = await whole.starts()

        for type in Set(starts.map(\.type)) {
            let setup = try await everything()
            let index = try #require(starts.firstIndex { $0.type == type })
            for _ in 0..<index { await setup.history.inject(nil) }
            await setup.history.inject(.refuse(HistoryStatus.invalidParameter.rawValue))
            let report = try await setup.run()
            if type == .workoutDetail {
                // The first workout has no detail in the end, but it takes another sync to learn that.
                #expect(report.isComplete)
                #expect(try await setup.database.missingWorkoutDetails().count == 1)
            } else {
                #expect(report.failures == [type: .history(.refused(.invalidParameter))])
                #expect(report.outcomes.count == StrapSync.order.count - 1)
                let state = try await setup.database.syncStates()[type]
                #expect(state?.cursor == nil && state?.lastSuccess == nil)
                #expect(try await setup.database.lastCompleteSync() == nil)
            }
            #expect(try await setup.run().isComplete)
            #expect(try await setup.database.contents() == expected, "\(type) failed")
        }
    }

    @Test func aMissingWorkoutDetailIsFetchedLater() async throws {
        let records = try syntheticHistory()
        let setup = try await Setup([
            .workoutSummary: [try #require(records[.workoutSummary]?.last)],
            .workoutDetail: try #require(records[.workoutDetail]),
        ])
        await setup.history.inject(nil, .refuse(HistoryStatus.invalidParameter.rawValue))
        try await setup.run()
        #expect(try await setup.database.workoutDetail(startingAt: workoutStart) == nil)
        try await setup.run()
        #expect(try await setup.database.workoutDetail(startingAt: workoutStart)?.heartRate.count == 1307)
        #expect(try await setup.database.missingWorkoutDetails().isEmpty)
    }

    @Test func cancellingKeepsWhatWasReadAndTheNextSyncGoesOn() async throws {
        let whole = try await everything()
        try await whole.run()
        let expected = try await whole.database.contents()

        for type in [HistoryType.activity, .stressAllDay, .workoutSummary] {
            let setup = try await everything()
            let running = OSAllocatedUnfairLock<Task<SyncReport, any Error>?>(initialState: nil)
            // The task waits until it can be found in `running`.
            let (gate, open) = AsyncStream<Void>.makeStream()
            let task = Task {
                for await _ in gate { break }
                return try await setup.run { progress in
                    if progress.type == type, progress.typeFraction > 0 { running.withLock { $0?.cancel() } }
                }
            }
            running.withLock { $0 = task }
            open.yield()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try await setup.cursors()[type] != nil)
            #expect(await !setup.history.isOpen)
            #expect(try await setup.run().isComplete)
            #expect(try await setup.database.contents() == expected)
        }
    }

    @Test func onlyOneRunAtATime() async throws {
        let setup = try await everything()
        await setup.strap.inject(.silence, at: .setTime)
        let session = try await setup.connect()
        let first = Task { try await setup.sync.run(with: session, timeZone: warsaw) }
        #expect(await eventually { await !setup.strap.received(on: 0x0047).isEmpty })
        await #expect(throws: SyncError.alreadyRunning) { try await setup.sync.run(with: session) }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await setup.sync.run(with: session, timeZone: warsaw).isComplete)
    }

    // MARK: Older history

    /// Resting heart rate and HRV SDNN of 300 days, one a day, and the usual two days of everything else.
    private func longHistory() throws -> [HistoryType: [SimulatedHistory.Record]] {
        var records = try syntheticHistory()
        for (type, tail) in [(HistoryType.restingHeartRate, [UInt8]()), (.hrvSDNN, [0x10, 0, 0])] {
            records[type] = (0..<300).map { index in
                let time = start - (299 - index) * 86_400
                var writer = ByteWriter()
                writer.u32(UInt32(time))
                writer.append([8, 50 + UInt8(index % 20)] + tail)
                return .init(time: time, bytes: writer.bytes)
            }
        }
        return records
    }

    /// A phone whose first sync, with an older version of the app, went back only 60 days.
    private func olderPhone() async throws -> Setup {
        let all = try longHistory()
        let setup = try await Setup(
            all.mapValues { $0.filter { $0.time >= Int(today.timeIntervalSince1970) - 60 * 86_400 } })
        try await setup.run()
        try await setup.database.writer.write { db in try db.execute(sql: "UPDATE sync_state SET is_past_read = 0") }
        for (type, records) in all { await setup.history.set(type, records: records) }
        return setup
    }

    private func pastStarts(_ setup: Setup, after count: Int) async -> [HistoryType] {
        await setup.starts(after: count).filter { $0.since < start - 390 * 86_400 }.map(\.type)
    }

    @Test func aNewPhoneReadsAllTheStrapKeepsOnce() async throws {
        let setup = try await Setup(longHistory())
        try await setup.run()
        let restingRates = try await setup.database.records(.restingHeartRate, in: 0..<start + 86_400)
        #expect(restingRates.count == 300)
        #expect(try await setup.database.records(.hrvSDNN, in: 0..<start + 86_400).count == 300)
        let count = await setup.history.starts.count
        try await setup.run()
        #expect(await pastStarts(setup, after: count).isEmpty)
    }

    @Test func aPhoneWithACursorReachesBackOnce() async throws {
        let whole = try await Setup(longHistory())
        try await whole.run()
        let setup = try await olderPhone()
        #expect(try await setup.database.records(.restingHeartRate, in: 0..<start + 86_400).count < 70)
        let cursors = try await setup.cursors()
        let count = await setup.history.starts.count

        let report = try await setup.run()
        #expect(report.isComplete)
        #expect(await pastStarts(setup, after: count) == [.restingHeartRate, .hrvSDNN])
        #expect(try await setup.cursors() == cursors)
        #expect(try await setup.database.contents() == whole.database.contents())

        let after = await setup.history.starts.count
        try await setup.run()
        #expect(await setup.starts(after: after).allSatisfy { $0.since == cursors[$0.type] })
        #expect(try await setup.database.contents() == whole.database.contents())
    }

    @Test(arguments: [UInt8(0x01), 0x02, 0x03]) func aLostLinkWhileReachingBackLosesNothing(command: UInt8) async throws
    {
        let whole = try await Setup(longHistory())
        try await whole.run()
        let expected = try await whole.database.contents()
        // Later than the first chunks of the older resting heart rate.
        for index in [8, 20, 40] {
            let setup = try await olderPhone()
            let cursors = try await setup.cursors()
            await setup.strap.inject(
                .disconnect, at: .message(endpoint: Self.historyEndpoint, command: command), skipping: index)
            await #expect(throws: StrapError.self) { try await setup.run() }
            for (type, cursor) in cursors { #expect(try await setup.cursors()[type] == cursor) }
            #expect(try await setup.run().isComplete)
            #expect(try await setup.database.contents() == expected, "interrupted at \(index)")
        }
    }

    @Test func aStrapThatRefusesOlderHistoryIsAskedAgainAndHoldsNothingUp() async throws {
        let setup = try await olderPhone()
        let count = await setup.history.starts.count
        try await setup.run()
        let starts = await setup.starts(after: count)
        let index = try #require(starts.firstIndex { $0.since < start - 390 * 86_400 })

        let other = try await olderPhone()
        for _ in 0..<index { await other.history.inject(nil) }
        await other.history.inject(.refuse(HistoryStatus.invalidParameter.rawValue))
        #expect(try await other.run().isComplete)
        #expect(try await other.database.syncStates()[.restingHeartRate]?.isPastRead == false)
        #expect(try await other.run().isComplete)
        #expect(try await other.database.contents() == setup.database.contents())
    }

    // MARK: Nothing old is lost

    /// A year later the strap has only new records. What it had before stays, with its results.
    @Test func whatTheStrapForgotStaysOnThePhone() async throws {
        let setup = try await everything()
        try await setup.run()
        let old = try await setup.database.contents()
        let year = CalendarDay(year: 2026, month: 1, day: 1)...CalendarDay(year: 2026, month: 12, day: 31)
        let trainings = try await setup.database.strapTrainings(in: year)
        let nights = try await setup.database.nights(in: year)
        #expect(!trainings.trainings.isEmpty && !nights.isEmpty)

        let later = today.addingTimeInterval(400 * 86_400)
        let sync = StrapSync(database: setup.database, clock: ManualClock(), now: { later })
        for (type, records) in try syntheticHistory(from: start + 400 * 86_400)
        where ![.workoutSummary, .workoutDetail, .workoutEffect, .recoveryHeartRate].contains(type) {
            await setup.history.set(type, records: records)
        }
        for type in [HistoryType.workoutSummary, .workoutDetail, .workoutEffect, .recoveryHeartRate] {
            await setup.history.set(type, records: [])
        }
        for _ in 0..<2 {
            let session = try await setup.connect()
            #expect(try await sync.run(with: session, timeZone: warsaw).isComplete)
            await session.disconnect()
        }

        let new = try await setup.database.contents()
        for (table, rows) in old where table != "sync_state" {
            #expect(Set(rows).isSubset(of: new[table] ?? []), "\(table)")
        }
        #expect(try await setup.database.strapTrainings(in: year) == trainings)
        #expect(try await setup.database.nights(in: year) == nights)
        #expect(try #require(new["sleep_day"]).count > 3)
    }

    // MARK: Clock and time zone

    @Test func setsTheClockBeforeReading() async throws {
        let setup = try await everything()
        try await setup.run(timeZone: tokyo)
        let messages = await setup.strap.received
        let time = try #require(messages.firstIndex { $0.endpoint == 0x0047 })
        #expect(messages[time].payload == TimeSync.setRequest(today, timeZone: tokyo))
        #expect(time < (try #require(messages.firstIndex { $0.endpoint == Self.historyEndpoint })))
        #expect(messages.filter { $0.endpoint == 0x0047 }.count == 1)
    }

    @Test func aStrapThatRefusesTheTimeIsStillRead() async throws {
        let setup = try await everything()
        await setup.strap.inject(.reply([[0x06, 0x00]]), at: .setTime)
        let report = try await setup.run()
        #expect(!report.isStrapClockSet)
        #expect(report.isComplete)
    }

    /// Half of the data before a flight, half after it, in both directions.
    @Test(arguments: [(warsaw, tokyo), (tokyo, warsaw)])
    func changingTheTimeZoneBetweenSyncsLosesNothing(from: TimeZone, to: TimeZone) async throws {
        let later = try syntheticHistory()
        let earlier = later.mapValues { Array($0.prefix($0.count / 2)) }
        let stayed = try await Setup(earlier)
        let moved = try await Setup(earlier)
        try await stayed.run(timeZone: from)
        try await moved.run(timeZone: from)
        #expect(try await stayed.cursors() == moved.cursors())
        let count = await moved.history.starts.count
        for (type, records) in later {
            await stayed.history.set(type, records: records)
            await moved.history.set(type, records: records)
        }
        try await stayed.run(timeZone: from)
        #expect(try await moved.run(timeZone: to).isComplete)

        #expect(await moved.starts(after: count) == stayed.starts(after: count))
        #expect(try await moved.cursors() == stayed.cursors())
        let range = start - 86_400..<start + 5 * 86_400
        let minutes = try await moved.database.records(.activity, in: range)
        #expect(minutes.map(\.time) == (0..<50).map { start + $0 * 60 })
        #expect(try await minutes == stayed.database.records(.activity, in: range))
        #expect(
            try await moved.database.records(.hrvRMSSD, in: range)
                == stayed.database.records(.hrvRMSSD, in: range))
    }

    // MARK: Data that makes no sense

    @Test func unreadableHealthDataIsKeptAndAskedForAgain() async throws {
        var records = try syntheticHistory()
        records[.pai] = [.init(time: start, bytes: [9, 1, 2, 3])]
        let setup = try await Setup(records)
        for _ in 0..<2 {
            let report = try await setup.run()
            #expect(report.failures == [.pai: .unreadable(.unsupportedVersion(9))])
            #expect(try await setup.cursors()[.pai] == nil)
            #expect(try await setup.database.unreadChunks().map(\.payload) == [[9, 1, 2, 3]])
        }
        await setup.history.set(.pai, records: try #require(try syntheticHistory()[.pai]))
        #expect(try await setup.run().isComplete)
        #expect(try await setup.database.unreadChunks().isEmpty)
    }

    @Test func unreadableWorkoutRecordsDoNotHoldBackLaterOnes() async throws {
        var records = try syntheticHistory()
        let odd = workoutStart - 10_000
        for type in [HistoryType.workoutSummary, .workoutEffect, .recoveryHeartRate] {
            records[type]?.append(.init(time: odd, bytes: type == .workoutSummary ? [1, 0, 0, 0] : [0xFF]))
        }
        let setup = try await Setup(records)
        await setup.history.configure { $0.recordsPerChunk = 1 }
        let report = try await setup.run()
        #expect(report.isComplete)
        for type in [HistoryType.workoutSummary, .workoutEffect, .recoveryHeartRate] {
            #expect(report.outcomes[type] == .done(chunks: 3, unreadable: 1))
        }
        let day = CalendarDay(epochSeconds: workoutStart, timeZone: warsaw)
        let workouts = try await setup.database.workouts(in: day...day)
        #expect(workouts.count == 2)
        #expect(workouts.last?.effect != nil)
        #expect(workouts.last?.recovery?.heartRate == [125, nil, 105])
    }

    @Test func aCursorFromTheFutureDoesNotHideNewData() async throws {
        let setup = try await everything()
        try await setup.database.moveCursor(of: .workoutEffect, to: workoutStart + 30 * 86_400)
        let report = try await setup.run()
        #expect(report.outcomes[.workoutEffect] == .done(chunks: 2, unreadable: 0))
        #expect(try await setup.cursors()[.workoutEffect] == workoutStart + 1132)
    }

    // MARK: Progress

    @Test func progressGoesFromZeroToOne() async throws {
        let setup = try await everything()
        let seen = OSAllocatedUnfairLock(initialState: [SyncProgress]())
        try await setup.run { progress in seen.withLock { $0.append(progress) } }
        let steps = seen.withLock { $0 }
        #expect(steps.first?.type == .activity)
        #expect(steps.first?.fraction == 0)
        #expect(steps.last?.type == nil)
        #expect(steps.last?.fraction == 1)
        #expect(steps.map(\.fraction) == steps.map(\.fraction).sorted())
        // Three nights up to yesterday morning; 50 minutes of the day before, not most of 400 days.
        #expect(steps.contains { $0.type == .sleep && $0.typeFraction > 0.5 })
        #expect(steps.filter { $0.type == .activity }.allSatisfy { $0.typeFraction < 0.1 })
        #expect(steps.contains { $0.type == .activity && $0.typeFraction > 0 })
    }
}
