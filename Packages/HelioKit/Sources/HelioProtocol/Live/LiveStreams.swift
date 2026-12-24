import Foundation

/// One live heart rate reading. Nil `bpm` means "no reading" (for example the strap is not worn).
public struct HeartRateSample: Equatable, Sendable {
    public let date: Date
    public let bpm: Int?

    public init(date: Date, bpm: Int?) {
        self.date = date
        self.bpm = bpm
    }
}

/// The live measurements. The strap measures the heart rate once for everybody who listens: it starts with the
/// first stream and stops after the last one. Steps have one stream; starting another one ends the previous one.
///
/// A stream stops, and tells the strap to stop, when its consumer is cancelled, when nobody holds the stream any
/// more, and on `disconnect()` (which waits for the stop commands). Merely leaving a `for` loop while still
/// holding the stream does not stop it. A lost link ends the stream with an error.
enum LiveKind: Hashable, Sendable {
    case heartRate
    case steps
}

extension StrapSession {
    private static var keepAliveInterval: Duration { .seconds(10) }

    /// About one sample per second. Several streams can run at the same time, for example for a workout being
    /// recorded and for the screen in front of it.
    public func liveHeartRate() -> AsyncThrowingStream<HeartRateSample, any Error> {
        let (stream, output) = AsyncThrowingStream<HeartRateSample, any Error>.makeStream()
        let id = UUID()
        output.onTermination = { _ in Task { await self.removeHeartRateListener(id) } }
        heartRateListeners[id] = output
        if heartRateRelay == nil {
            let measurement = startLive(.heartRate) { session, output in try await session.runHeartRate(into: output) }
            let relay = UUID()
            heartRateRelay = (relay, Task { await self.relayHeartRate(measurement, as: relay) })
        }
        return stream
    }

    private func relayHeartRate(
        _ measurement: AsyncThrowingStream<HeartRateSample, any Error>, as relay: UUID
    ) async {
        var failure: (any Error)?
        do {
            for try await sample in measurement {
                guard heartRateRelay?.id == relay else { return }
                for listener in heartRateListeners.values { listener.yield(sample) }
            }
        } catch {
            failure = error
        }
        // Listeners that came after the last one had left belong to the next relay.
        guard heartRateRelay?.id == relay else { return }
        let listeners = heartRateListeners.values
        heartRateListeners = [:]
        heartRateRelay = nil
        for listener in listeners { listener.finish(throwing: failure) }
    }

    private func removeHeartRateListener(_ id: UUID) {
        guard heartRateListeners.removeValue(forKey: id) != nil, heartRateListeners.isEmpty else { return }
        heartRateRelay?.task.cancel()
        heartRateRelay = nil
    }

    /// Today's totals at the start, then whenever the strap reports new ones.
    public func liveSteps() -> AsyncThrowingStream<LiveSteps, any Error> {
        startLive(.steps) { session, output in try await session.runSteps(into: output) }
    }

    /// Ends every live stream and waits until the strap was told to stop.
    func stopLive() async {
        let tasks = Array(liveTasks.values)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    private func startLive<Value: Sendable>(
        _ kind: LiveKind,
        run: @escaping @Sendable (StrapSession, AsyncThrowingStream<Value, any Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<Value, any Error> {
        let (stream, output) = AsyncThrowingStream<Value, any Error>.makeStream()
        let previous = liveTasks[kind]
        previous?.cancel()
        let task = Task {
            // The old stream's stop commands must reach the strap before the new start commands.
            await previous?.value
            do {
                try Task.checkCancellation()
                guard self.isReady else { throw StrapError.notConnected }
                try await run(self, output)
                output.finish()
            } catch is CancellationError {
                output.finish()
            } catch {
                output.finish(throwing: error)
            }
        }
        liveTasks[kind] = task
        output.onTermination = { _ in task.cancel() }
        return stream
    }

    // MARK: - Heart rate

    private enum HeartRateSource: Sendable {
        case channel
        case measurement
    }

    private func runHeartRate(
        into output: AsyncThrowingStream<HeartRateSample, any Error>.Continuation
    ) async throws {
        // Listen first, so nothing is missed.
        let pushes = messages(on: Endpoint.heartRate)
        let measurements = values(from: .heartRateMeasurement)
        let answers = messages(on: Endpoint.liveControl)
        let answerLog = Task {
            // One status byte, not a measurement. Worth seeing, because its meaning is not confirmed.
            for try await answer in answers where answer.count <= 4 { self.log("live control answered \(answer.hex)") }
        }
        defer { answerLog.cancel() }
        var usesChannel = supports(Endpoint.heartRate) && supports(Endpoint.liveControl)
        do {
            if usesChannel {
                // The channel works without it.
                try? await setNotifications(true, for: .heartRateMeasurement)
                usesChannel = try await openChannelHeartRate()
                if !usesChannel { await stopHeartRate(usesChannel: true) }
            }
            if !usesChannel {
                try await setNotifications(true, for: .heartRateMeasurement)
                try await writeHeartRateControl(HeartRateCodec.legacyStart)
            }
            try await forwardHeartRate(
                pushes: pushes, measurements: measurements, usesChannel: usesChannel, into: output)
        } catch {
            await stopHeartRate(usesChannel: usesChannel)
            throw error
        }
        await stopHeartRate(usesChannel: usesChannel)
    }

    /// False when the strap does not confirm the subscription, so `2A39` has to be used.
    private func openChannelHeartRate() async throws -> Bool {
        try await send(Endpoint.liveControl, HeartRateCodec.open)
        do {
            let reply = try await request(
                Endpoint.heartRate, HeartRateCodec.subscribe, matching: HeartRateCodec.isSubscribeReply)
            if HeartRateCodec.isSubscribed(reply) { return true }
            log("live heart rate subscription refused, using 2A39")
        } catch StrapError.timeout {
            log("no reply to the live heart rate subscription, using 2A39")
        }
        return false
    }

    private func forwardHeartRate(
        pushes: AsyncThrowingStream<[UInt8], any Error>, measurements: AsyncThrowingStream<[UInt8], any Error>,
        usesChannel: Bool, into output: AsyncThrowingStream<HeartRateSample, any Error>.Continuation
    ) async throws {
        typealias Item = (source: HeartRateSource, reading: HeartRateCodec.Reading)
        let (merged, merge) = AsyncThrowingStream<Item, any Error>.makeStream()
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            if usesChannel {
                group.addTask {
                    do {
                        for try await payload in pushes {
                            if let reading = HeartRateCodec.push(payload) { merge.yield((.channel, reading)) }
                        }
                        merge.finish()
                    } catch {
                        merge.finish(throwing: error)
                    }
                }
            }
            group.addTask {
                do {
                    for try await value in measurements {
                        if let reading = HeartRateCodec.measurement(value) { merge.yield((.measurement, reading)) }
                    }
                    merge.finish()
                } catch {
                    merge.finish(throwing: error)
                }
            }
            group.addTask { try await self.keepHeartRateAlive(usesChannel: usesChannel) }

            // Both sources carry the same readings, so only one is passed on: the first to speak, until the
            // other one delivers `silentAfter` readings in a row without it.
            let silentAfter = 3
            var chosen: HeartRateSource?
            var missed = 0
            for try await (source, reading) in merged {
                if let current = chosen, current != source {
                    missed += 1
                    guard missed >= silentAfter else { continue }
                }
                if chosen != source { log("live heart rate comes from the \(source)") }
                chosen = source
                missed = 0
                output.yield(HeartRateSample(date: Date(), bpm: reading.bpm))
            }
            try Task.checkCancellation()
        }
    }

    /// Every 10 s until cancelled. A failed write is only logged; a lost link ends the stream elsewhere.
    private func keepHeartRateAlive(usesChannel: Bool) async throws {
        while true {
            try await clock.sleep(for: Self.keepAliveInterval)
            do {
                if usesChannel {
                    try await send(Endpoint.liveControl, HeartRateCodec.keepAlive)
                } else {
                    try await writeHeartRateControl(HeartRateCodec.legacyKeepAlive)
                }
            } catch {
                try Task.checkCancellation()
                log("live heart rate keep-alive failed: \(error)")
            }
        }
    }

    private func stopHeartRate(usesChannel: Bool) async {
        // A task of its own: the stop commands must go out although the stream's task is cancelled.
        await Task {
            if usesChannel {
                try? await self.send(Endpoint.liveControl, HeartRateCodec.close)
                try? await self.send(Endpoint.heartRate, HeartRateCodec.unsubscribe)
            } else {
                try? await self.writeHeartRateControl(HeartRateCodec.legacyStop)
            }
            try? await self.setNotifications(false, for: .heartRateMeasurement)
        }.value
    }

    // MARK: - Steps

    private func runSteps(into output: AsyncThrowingStream<LiveSteps, any Error>.Continuation) async throws {
        let messages = messages(on: Endpoint.steps)
        do {
            try await send(Endpoint.steps, StepsCodec.query)
            try await send(Endpoint.steps, StepsCodec.notifyOn)
            for try await payload in messages {
                if let totals = StepsCodec.totals(payload) { output.yield(totals) }
            }
            try Task.checkCancellation()
        } catch {
            await stopSteps()
            throw error
        }
        await stopSteps()
    }

    private func stopSteps() async {
        await Task { try? await self.send(Endpoint.steps, StepsCodec.notifyOff) }.value
    }
}
