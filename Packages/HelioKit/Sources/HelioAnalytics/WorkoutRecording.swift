/// What one workout amounts to. The live screen and the saved workout both get their numbers from here, so they
/// cannot differ.
public struct WorkoutFigures: Equatable, Sendable {
    /// From start to end without pauses.
    public let activeSeconds: Int
    public let pausedSeconds: Int
    /// Active time with a known heart rate.
    public let measuredSeconds: Int
    /// Active stretches without a heart rate, longer than `ZoneTimes.longestGap`.
    public let gaps: [Range<Int>]
    /// Nil without a maximum heart rate.
    public let zones: ZoneTimes?
    /// Nil without any reading.
    public let averageHeartRate: Double?
    public let highestHeartRate: Double?

    public init(_ workout: WorkoutInput, maximum: MaximumHeartRate?) {
        let pauses = workout.pauses.map { $0.clamped(to: workout.start..<max(workout.start, workout.end)) }
            .filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        let readings = workout.heartRate.filter { $0.isHeartRate && workout.isActive(at: $0.time) }
            .sorted { $0.time < $1.time }
        pausedSeconds = pauses.reduce(0) { $0 + $1.count }
        activeSeconds = max(0, workout.end - workout.start - pausedSeconds)
        // How much was measured does not depend on the maximum, only the split into zones does.
        let times = (maximum ?? Self.anyMaximum).map { ZoneTimes(workout, maximum: $0) }
        measuredSeconds = times?.measuredSeconds ?? 0
        zones = maximum == nil ? nil : times
        averageHeartRate =
            readings.isEmpty ? nil : readings.reduce(0) { $0 + $1.value } / Double(readings.count)
        highestHeartRate = readings.map(\.value).max()

        var gaps: [Range<Int>] = []
        var next = 0
        var from = workout.start
        func close(at time: Int) {
            if time - from > ZoneTimes.longestGap { gaps.append(from..<time) }
        }
        for stop in pauses + [workout.end..<workout.end] {
            while next < readings.count, readings[next].time < stop.lowerBound {
                close(at: readings[next].time)
                from = readings[next].time
                next += 1
            }
            close(at: stop.lowerBound)
            from = stop.upperBound
        }
        self.gaps = gaps
    }

    private static let anyMaximum = MaximumHeartRate(tested: MaximumHeartRate.Rules.tested.lowerBound)

    /// Not rest: nobody knows what the heart did then.
    public var missingSeconds: Int { max(0, activeSeconds - measuredSeconds) }
}

/// A workout while the phone records it. Times are UTC epoch seconds.
public struct WorkoutRecording: Equatable, Sendable {
    public let start: Int
    public private(set) var pauses: [Range<Int>]
    /// Set while the workout is paused.
    public private(set) var pausedSince: Int?
    /// In order of time.
    public private(set) var heartRate: [Sample]

    public init(start: Int, pauses: [Range<Int>] = [], pausedSince: Int? = nil, heartRate: [Sample] = []) {
        self.start = start
        self.pauses = pauses
        self.pausedSince = pausedSince
        self.heartRate = heartRate
    }

    /// False for a reading that does not belong to the workout: during a pause, not newer than the last one, or
    /// not a heart rate at all.
    public mutating func add(_ sample: Sample) -> Bool {
        guard sample.isHeartRate, pausedSince == nil, sample.time >= earliest else { return false }
        heartRate.append(sample)
        return true
    }

    public mutating func pause(at time: Int) {
        guard pausedSince == nil else { return }
        pausedSince = max(time, earliest)
    }

    public mutating func resume(at time: Int) {
        guard let since = pausedSince else { return }
        pauses.append(since..<max(time, since + 1))
        pausedSince = nil
    }

    /// Where the workout ends when it is ended at `time`: a pause at the end is not a part of it.
    public func end(at time: Int) -> Int { pausedSince ?? max(time, earliest) }

    /// The last moment something is known about: a reading, a pause or the start.
    public var lastSign: Int { pausedSince ?? earliest }

    /// The workout as it would be saved at `time`.
    public func input(at time: Int) -> WorkoutInput {
        WorkoutInput(start: start, end: end(at: time), pauses: pauses, heartRate: heartRate)
    }

    /// Everything before it is taken.
    private var earliest: Int {
        max(start, pauses.last?.upperBound ?? start, heartRate.last.map { $0.time + 1 } ?? start)
    }
}
