import Foundation
import HelioTestSupport
import Testing
import os

@testable import HelioProtocol
@testable import HelioStore
@testable import HelioSync

@Suite(.timeLimit(.minutes(2))) struct SyncLoopTests {
    private let clock = ManualClock()
    private let events = OSAllocatedUnfairLock(initialState: [String]())

    private func names() -> [String] { events.withLock { $0 } }

    /// The wall clock moves together with `clock`.
    private func loop(_ setup: Setup) -> SyncLoop {
        SyncLoop(
            database: setup.database, clock: clock,
            now: { [clock] in today + clock.now.offset / .seconds(1) },
            onEvent: { [events] event in
                let name =
                    switch event {
                    case .started: "started"
                    case .progress: ""
                    case .finished: "finished"
                    case .interrupted: "interrupted"
                    }
                if !name.isEmpty { events.withLock { $0.append(name) } }
            })
    }

    @Test func syncsAtOnceAndThenEveryHour() async throws {
        let setup = try await Setup(syntheticHistory())
        let loop = loop(setup)
        let session = try await setup.connect()
        let running = Task { try await loop.run(with: session) }
        #expect(await eventually { names() == ["started", "finished"] })
        #expect(await eventually { clock.isSleeping(for: .seconds(3600)) })
        #expect(await !loop.isDue)
        clock.advance(by: .seconds(3600))
        #expect(await eventually { names().count == 4 })

        // The user does not want to wait.
        #expect(await eventually { clock.isSleeping(for: .seconds(3600)) })
        await loop.syncNow()
        #expect(await eventually { names().count == 6 })
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
    }

    @Test func aNewLinkSoonAfterASyncDoesNotSyncAgain() async throws {
        let setup = try await Setup(syntheticHistory())
        try await setup.database.markSynced(.wholeSync, at: today - 600)
        let session = try await setup.connect()
        let loop = loop(setup)
        let running = Task { try await loop.run(with: session) }
        #expect(await eventually { clock.isSleeping(for: .seconds(3000)) })
        #expect(names().isEmpty)
        running.cancel()
        _ = await running.result
    }

    @Test func aLostLinkKeepsResultsAndTheNextSessionGoesOn() async throws {
        let setup = try await Setup(syntheticHistory())
        // The first types get through.
        await setup.strap.inject(
            .disconnect, at: .message(endpoint: 0x004B, command: 0x01), skipping: 3)
        let loop = loop(setup)
        let first = try await setup.connect()
        await #expect(throws: StrapError.connectionLost) { try await loop.run(with: first) }
        #expect(names() == ["started", "interrupted"])
        #expect(try await setup.database.records(.activity, in: start..<start + 86_400).isEmpty == false)
        // Worked out although the sync did not end: nothing is left to do.
        let before = try await setup.database.contents()
        try await setup.database.updateDailyResults(now: today)
        #expect(try await setup.database.contents() == before)

        let second = try await setup.connect()
        let running = Task { try await loop.run(with: second) }
        #expect(await eventually { names() == ["started", "interrupted", "started", "finished"] })
        #expect(try await setup.database.lastCompleteSync() != nil)
        running.cancel()
        _ = await running.result
    }
}
