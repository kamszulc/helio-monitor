import Foundation
import HelioTestSupport
import Testing
import os

@testable import HelioProtocol

/// Collects a stream's values in the background.
private final class Collector<Value: Sendable>: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (values: [Value](), finished: false, failed: false))
    private let task: Task<Void, Never>

    var values: [Value] { state.withLock { $0.values } }
    var finished: Bool { state.withLock { $0.finished } }
    var failed: Bool { state.withLock { $0.failed } }

    init(_ stream: AsyncThrowingStream<Value, any Error>) {
        let state = state
        task = Task {
            do {
                for try await value in stream { state.withLock { $0.values.append(value) } }
            } catch {
                state.withLock { $0.failed = true }
            }
            state.withLock { $0.finished = true }
        }
    }

    func cancel() { task.cancel() }
}

@Suite(.timeLimit(.minutes(1))) struct LiveStreamsTests {
    private let key: AuthKey
    private let clock = ManualClock()

    init() throws { key = try AuthKey(bytes: (0..<16).map { 0x30 + $0 }) }

    /// A strap that answers like the verified one did: `05 03` to open, `05 02` to each keep-alive.
    private func makeStrap(
        services: [UInt16: Bool] = SimulatedStrap.defaultServices, subscribeStatus: UInt8 = 1
    ) async -> SimulatedStrap {
        let strap = SimulatedStrap(authKey: key, services: services)
        await strap.respond(on: Endpoint.liveControl) { payload in
            let status: UInt8 = payload == HeartRateCodec.keepAlive ? 0x02 : 0x03
            return [.message(endpoint: Endpoint.liveControl, payload: [0x05, status])]
        }
        await strap.respond(on: Endpoint.heartRate) { payload in
            payload == HeartRateCodec.subscribe
                ? [.message(endpoint: Endpoint.heartRate, payload: [0x04, subscribeStatus])] : []
        }
        return strap
    }

    private func connected(_ strap: SimulatedStrap) async throws -> StrapSession {
        var timeouts = StrapSession.Timeouts()
        // Told apart from the 10 s keep-alive on the manual clock.
        timeouts.request = .seconds(9)
        let session = StrapSession(transport: strap, authKey: key, timeouts: timeouts, clock: clock)
        try await session.connect()
        return session
    }

    private func sent(_ strap: SimulatedStrap, _ endpoint: UInt16) async -> [[UInt8]] {
        await strap.received(on: endpoint).map(\.payload)
    }

    private func waitForKeepAlive() async {
        #expect(await eventually { clock.isSleeping(for: .seconds(10)) })
    }

    private func push(_ strap: SimulatedStrap, _ bpm: UInt8) async throws {
        try await strap.push(endpoint: Endpoint.heartRate, payload: [0x05, bpm, 0])
    }

    // MARK: - Parsing

    @Test func zeroAnd255AreNoReading() {
        #expect(HeartRateCodec.push([0x05, 0, 0])?.bpm == nil)
        #expect(HeartRateCodec.push([0x05, 255, 0])?.bpm == nil)
        #expect(HeartRateCodec.push([0x05, 61, 0])?.bpm == 61)
        #expect(HeartRateCodec.measurement([0x00, 0])?.bpm == nil)
        #expect(HeartRateCodec.measurement([0x00, 255])?.bpm == nil)
        #expect(HeartRateCodec.push([0x04, 0x01]) == nil)
        #expect(HeartRateCodec.push([0x05, 61]) == nil)
    }

    @Test func measurementIn8And16Bits() {
        #expect(HeartRateCodec.measurement([0x00, 72])?.bpm == 72)
        #expect(HeartRateCodec.measurement([0x01, 72, 0])?.bpm == 72)
        #expect(HeartRateCodec.measurement([0x01, 0x2C, 0x01])?.bpm == nil)  // 300
        #expect(HeartRateCodec.measurement([0x01, 72]) == nil)
        #expect(HeartRateCodec.measurement([]) == nil)
        // Contact detection supported, no contact; then with contact.
        #expect(HeartRateCodec.measurement([0x04, 72])?.bpm == nil)
        #expect(HeartRateCodec.measurement([0x06, 72])?.bpm == 72)
    }

    @Test func stepRecords() throws {
        let push = try [UInt8](hex: "07 0c ed000000 b1000000 0e000000")
        #expect(StepsCodec.totals(push) == LiveSteps(steps: 237, distanceMeters: 177, calories: 14))
        let withActivities = try [UInt8](hex: "0401 0f 64000000 01000000 02000000 50000000 05000000")
        #expect(StepsCodec.totals(withActivities) == LiveSteps(steps: 100, distanceMeters: 80, calories: 5))
        let bare = LiveSteps(steps: 100, distanceMeters: nil, calories: nil)
        #expect(StepsCodec.totals(try [UInt8](hex: "07 00 64000000")) == bare)
        #expect(StepsCodec.totals(try [UInt8](hex: "07 0c 64000000 50000000")) == bare)
        #expect(StepsCodec.totals([0x06, 0x01, 0x01]) == nil)
        #expect(StepsCodec.totals([0x04, 0x05]) == nil)
        #expect(StepsCodec.totals([0x07, 0x00, 0x01]) == nil)
    }

    // MARK: - Heart rate

    @Test func startsKeepsAliveAndStopsOnCancel() async throws {
        let strap = await makeStrap()
        let session = try await connected(strap)
        let samples = Collector(await session.liveHeartRate())
        await waitForKeepAlive()
        #expect(await sent(strap, Endpoint.liveControl) == [HeartRateCodec.open])
        #expect(await sent(strap, Endpoint.heartRate) == [HeartRateCodec.subscribe])
        #expect(await strap.subscriptions.contains(.heartRateMeasurement))

        for count in 2...3 {
            await waitForKeepAlive()
            clock.advance(by: .seconds(10))
            #expect(await eventually { await sent(strap, Endpoint.liveControl).count == count })
        }
        #expect(await sent(strap, Endpoint.liveControl).last == HeartRateCodec.keepAlive)

        // The `05 02` and `05 03` answers did not end the stream.
        try await push(strap, 64)
        #expect(await eventually { samples.values.map(\.bpm) == [64] })
        #expect(!samples.finished)

        samples.cancel()
        #expect(await eventually { await sent(strap, Endpoint.heartRate).last == HeartRateCodec.unsubscribe })
        #expect(await sent(strap, Endpoint.liveControl).last == HeartRateCodec.close)
        #expect(await eventually { await !strap.subscriptions.contains(.heartRateMeasurement) })
        #expect(await eventually { !clock.isSleeping(for: .seconds(10)) })
        #expect(await strap.heartRateControlWrites.isEmpty)
    }

    @Test func twoSourcesGiveOneSamplePerSecond() async throws {
        let strap = await makeStrap()
        let session = try await connected(strap)
        let samples = Collector(await session.liveHeartRate())
        await waitForKeepAlive()

        for second in 0..<5 {
            let bpm = UInt8(60 + second)
            try await push(strap, bpm)
            try await strap.notify(.heartRateMeasurement, [0x00, bpm])
            #expect(await eventually { samples.values.count == second + 1 })
            clock.advance(by: .seconds(1))
        }
        #expect(samples.values.map(\.bpm) == [60, 61, 62, 63, 64])
        await session.disconnect()
    }

    @Test func otherSourceTakesOverWhenTheFirstGoesSilent() async throws {
        let strap = await makeStrap()
        let session = try await connected(strap)
        let samples = Collector(await session.liveHeartRate())
        await waitForKeepAlive()

        try await push(strap, 60)
        #expect(await eventually { samples.values.count == 1 })
        for bpm: UInt8 in 61...64 { try await strap.notify(.heartRateMeasurement, [0x00, bpm]) }
        #expect(await eventually { samples.values.map(\.bpm) == [60, 63, 64] })
        await session.disconnect()
    }

    @Test func disconnectStopsTheStrapFirst() async throws {
        let strap = await makeStrap()
        let session = try await connected(strap)
        let samples = Collector(await session.liveHeartRate())
        await waitForKeepAlive()

        await session.disconnect()

        #expect(await sent(strap, Endpoint.liveControl).last == HeartRateCodec.close)
        #expect(await sent(strap, Endpoint.heartRate).last == HeartRateCodec.unsubscribe)
        #expect(await eventually { samples.finished })
        #expect(!samples.failed)
    }

    @Test func lostLinkEndsTheStreamWithAnError() async throws {
        let strap = await makeStrap()
        let session = try await connected(strap)
        let samples = Collector(await session.liveHeartRate())
        await waitForKeepAlive()

        await strap.dropConnection()

        #expect(await eventually { samples.finished })
        #expect(samples.failed)
    }

    @Test func listenersShareOneMeasurement() async throws {
        let strap = await makeStrap()
        let session = try await connected(strap)
        let first = Collector(await session.liveHeartRate())
        await waitForKeepAlive()
        try await push(strap, 60)
        #expect(await eventually { first.values.count == 1 })
        let second = Collector(await session.liveHeartRate())
        try await push(strap, 61)
        #expect(await eventually { first.values.map(\.bpm) == [60, 61] && second.values.map(\.bpm) == [61] })

        // One that leaves does not disturb the other.
        second.cancel()
        #expect(await eventually { await session.heartRateListeners.count == 1 })
        try await push(strap, 62)
        #expect(await eventually { first.values.map(\.bpm) == [60, 61, 62] })
        #expect(await sent(strap, Endpoint.heartRate) == [HeartRateCodec.subscribe])
        #expect(!first.finished)

        // The strap stops after the last one, and measures again for the next.
        first.cancel()
        #expect(await eventually { await sent(strap, Endpoint.heartRate).last == HeartRateCodec.unsubscribe })
        let third = Collector(await session.liveHeartRate())
        #expect(
            await eventually {
                await sent(strap, Endpoint.heartRate)
                    == [HeartRateCodec.subscribe, HeartRateCodec.unsubscribe, HeartRateCodec.subscribe]
            })
        let fourth = Collector(await session.liveHeartRate())
        await strap.dropConnection()
        #expect(await eventually { third.failed && fourth.failed })
    }

    @Test(arguments: [true, false]) func usesControlPointWithoutChannelHeartRate(listed: Bool) async throws {
        var services = SimulatedStrap.defaultServices
        if !listed { services[Endpoint.heartRate] = nil }
        // Listed, but the strap refuses the subscription.
        let strap = await makeStrap(services: services, subscribeStatus: 0)
        let session = try await connected(strap)
        let samples = Collector(await session.liveHeartRate())
        await waitForKeepAlive()
        #expect(await strap.heartRateControlWrites == [HeartRateCodec.legacyStart])

        clock.advance(by: .seconds(10))
        #expect(await eventually { await strap.heartRateControlWrites.last == HeartRateCodec.legacyKeepAlive })
        try await strap.notify(.heartRateMeasurement, [0x00, 58])
        #expect(await eventually { samples.values.map(\.bpm) == [58] })

        samples.cancel()
        #expect(await eventually { await strap.heartRateControlWrites.last == HeartRateCodec.legacyStop })
    }

    @Test func notConnected() async throws {
        let session = StrapSession(transport: await makeStrap(), authKey: key, clock: clock)
        let samples = Collector(await session.liveHeartRate())
        #expect(await eventually { samples.finished })
        #expect(samples.failed)
    }

    // MARK: - Steps

    @Test func stepsAreQueriedPushedAndTurnedOff() async throws {
        let strap = await makeStrap()
        await strap.respond(on: Endpoint.steps) { payload in
            switch payload {
            case StepsCodec.query:
                [.message(endpoint: Endpoint.steps, payload: [0x04, 0x01, 0x00, 10, 0, 0, 0])]
            case StepsCodec.notifyOn: [.message(endpoint: Endpoint.steps, payload: [0x06, 0x01, 0x01])]
            default: []
            }
        }
        let session = try await connected(strap)
        let totals = Collector(await session.liveSteps())
        #expect(await eventually { totals.values.map(\.steps) == [10] })
        try await strap.push(endpoint: Endpoint.steps, payload: [0x07, 0x00, 12, 0, 0, 0])
        #expect(await eventually { totals.values.map(\.steps) == [10, 12] })

        totals.cancel()
        #expect(await eventually { await sent(strap, Endpoint.steps).last == StepsCodec.notifyOff })
        #expect(
            await sent(strap, Endpoint.steps) == [StepsCodec.query, StepsCodec.notifyOn, StepsCodec.notifyOff])
    }
}
