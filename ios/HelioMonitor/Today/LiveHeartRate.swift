import Foundation
import HelioLanguage
import HelioProtocol
import Observation

/// Live heart rate for a screen. The strap measures only while `follow` runs, so the screen runs it only while the
/// user can see it.
@MainActor @Observable
final class LiveHeartRate {
    enum Status: Equatable {
        case notConnected, waiting, measuring, noPulse, interrupted
        /// The strap accepts the request and sends nothing, for example on the charger.
        case silent
    }

    static let traceLength: TimeInterval = 120

    private(set) var status = Status.waiting
    /// Nil when there is no current reading.
    private(set) var beatsPerMinute: Int?
    /// The last two minutes. A lost pulse is a gap.
    private(set) var trace: [TrendPoint] = []

    /// A number older than this is not live anymore.
    private let freshness: Duration
    private let retryPause: Duration
    /// A connected strap that says nothing for this long is asked again.
    private let silence: Duration
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var lastArrival = ContinuousClock.now

    init(
        freshness: Duration = .seconds(10), retryPause: Duration = .seconds(5), silence: Duration = .seconds(20)
    ) {
        self.freshness = freshness
        self.retryPause = retryPause
        self.silence = silence
    }

    /// Runs until cancelled, which also tells the strap to stop.
    func follow(_ strap: StrapModel) async {
        visit += 1
        let visit = visit
        clear(strap.isConnected ? .waiting : .notConnected)
        // The next visit may begin before this one has ended.
        defer { if visit == self.visit { clear(strap.isConnected ? .waiting : .notConnected) } }
        while strap.isConnected, !Task.isCancelled {
            var isSilent = false
            if let stream = await strap.liveHeartRate() { isSilent = await read(stream, visit: visit) }
            guard !Task.isCancelled, visit == self.visit else { return }
            clear(isSilent ? .silent : .interrupted)
            try? await Task.sleep(for: retryPause)
        }
    }

    /// Until the stream ends, or falls silent: then true.
    private func read(_ stream: AsyncThrowingStream<HeartRateSample, any Error>, visit: Int) async -> Bool {
        lastArrival = .now
        let reading = Task {
            do {
                for try await sample in stream where visit == self.visit { take(sample) }
            } catch {
                // Shown as `interrupted`.
            }
        }
        let watchdog = Task {
            while true {
                let left = silence - (.now - lastArrival)
                if left <= .zero { break }
                do { try await Task.sleep(for: left) } catch { return false }
            }
            reading.cancel()
            return true
        }
        await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
        watchdog.cancel()
        return await watchdog.value
    }

    /// A number is still to come: the measurement started, or the app is still connecting to the strap.
    func isWaiting(for strap: StrapModel) -> Bool {
        strap.isConnected ? status == .waiting : strap.isAwaitingData
    }

    /// Under the number: the range of the trace, or why there is no number.
    var note: String {
        switch status {
        case .notConnected: return localized(.Today.liveNotConnected)
        case .waiting: return localized(.Common.waitingReading)
        case .noPulse: return localized(.Today.liveNoPulse)
        case .silent: return localized(.Today.liveSilent)
        case .interrupted: return localized(.Today.liveInterrupted)
        case .measuring:
            let values = trace.compactMap(\.value).map { Int($0) }
            guard let low = values.min(), let high = values.max() else { return localized(.Today.liveNow) }
            return localized(.Today.liveLastMinutes(range: low == high ? "\(low)" : "\(low)–\(high)"))
        }
    }

    private func take(_ sample: HeartRateSample) {
        lastArrival = .now
        beatsPerMinute = sample.bpm
        status = sample.bpm == nil ? .noPulse : .measuring
        trace.removeAll { sample.date.timeIntervalSince($0.date) >= Self.traceLength || $0.date == sample.date }
        trace.append(TrendPoint(date: sample.date, value: sample.bpm.map(Double.init)))
        expiry?.cancel()
        expiry = Task { [weak self, freshness] in
            try? await Task.sleep(for: freshness)
            guard !Task.isCancelled, let self else { return }
            beatsPerMinute = nil
            status = .noPulse
        }
    }

    private func clear(_ status: Status) {
        expiry?.cancel()
        beatsPerMinute = nil
        trace = []
        self.status = status
    }
}
