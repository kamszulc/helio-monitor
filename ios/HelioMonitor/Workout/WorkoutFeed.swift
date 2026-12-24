import Foundation
import HelioDemo
import HelioProtocol

/// Where a recorded workout gets its heart rate from.
@MainActor protocol WorkoutFeed: AnyObject {
    /// Observable.
    var isConnected: Bool { get }
    /// Ends with the link or with its consumer. Nil without a connection.
    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>?
    /// Percent; nil when the strap does not say.
    func batteryLevel() async -> Int?
    /// Asks for a normal sync, unless the user has disconnected the strap.
    func requestSync() async
}

/// The real one. It works without any screen, which `StrapModel` does not.
extension StrapService: WorkoutFeed {
    func batteryLevel() async -> Int? { try? await session?.readBattery().level }
    func requestSync() async { if state == .running { await syncNow() } }
}

extension StrapModel: WorkoutFeed {
    func batteryLevel() async -> Int? { reading?.batteryLevel }
}

/// An effort through all zones, on the clock of the sample data.
@MainActor final class DemoWorkoutFeed: WorkoutFeed {
    private let data: AppData
    private let demo: DemoData

    init(_ data: AppData, demo: DemoData) {
        self.data = data
        self.demo = demo
    }

    var isConnected: Bool { demo.isStrapNearby }
    func batteryLevel() async -> Int? { isConnected ? demo.battery.level : nil }
    func requestSync() async {}

    func liveHeartRate() async -> AsyncThrowingStream<HeartRateSample, any Error>? {
        guard isConnected else { return nil }
        let (stream, output) = AsyncThrowingStream<HeartRateSample, any Error>.makeStream()
        let task = Task { [data, demo] in
            do {
                for try await sample in demo.liveHeartRate(.workout, every: DemoLaunch.workoutPace()) {
                    output.yield(HeartRateSample(date: data.now, bpm: sample.bpm))
                }
                output.finish()
            } catch {
                output.finish(throwing: error)
            }
        }
        output.onTermination = { _ in task.cancel() }
        return stream
    }
}
