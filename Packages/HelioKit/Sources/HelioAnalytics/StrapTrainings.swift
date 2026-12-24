/// One workout record of the strap. Times are UTC epoch seconds, ends are exclusive.
public struct StrapActivity: Equatable, Sendable {
    /// Someone said that this was a training, so nothing hides it.
    public struct Confirmation: Equatable, Sendable {
        /// Any name that is different for different kinds of training. Nil when it was not told.
        public let kind: String?

        public init(kind: String? = nil) { self.kind = kind }
    }

    /// The start of the whole record, which names it.
    public let recordedStart: Int
    /// The end of the effort in the whole record. Nil: not known.
    public let recordedEnd: Int?
    public let start: Int
    /// When the effort ended, without the wait in which the strap checks that it is over. Nil: not known.
    public let end: Int?
    public let confirmation: Confirmation?
    let window: Range<Int>?
    /// Nil for movement the strap noticed by itself.
    public let sport: Int?
    /// Of every minute, at least from `start` to `end`.
    public let heartRate: [Sample]
    /// Steps per minute.
    public let steps: [Sample]
    /// Of the day it started on. Nil: not known.
    public let reserve: HeartRateReserve?

    /// - Parameters:
    ///   - activeSeconds: What the strap counted, `WorkoutSummary.totalSeconds`.
    ///   - recordingEnd: `StoredWorkout.endTime`.
    ///   - window: The part that was a training according to the user. Nil: all of it.
    public init(
        start: Int, activeSeconds: Int?, recordingEnd: Int?, sport: Int?, heartRate: [Sample] = [],
        steps: [Sample] = [], reserve: HeartRateReserve? = nil, window: Range<Int>? = nil,
        confirmation: Confirmation? = nil
    ) {
        recordedStart = start
        if sport == nil, let activeSeconds, let recordingEnd {
            // Never cuts off more than the wait: anything longer has another reason.
            recordedEnd = min(recordingEnd, max(start + activeSeconds, recordingEnd - StrapTrainings.Rules.idleSeconds))
        } else {
            recordedEnd = recordingEnd
        }
        self.start = max(start, window?.lowerBound ?? start)
        end = recordedEnd.map { min($0, window?.upperBound ?? $0) }
        self.confirmation = confirmation
        self.window = window
        self.sport = sport
        self.heartRate = heartRate
        self.steps = steps
        self.reserve = reserve
    }

    public var activeSeconds: Int? { end.map { max(0, $0 - start) } }

    /// The user kept no part of it.
    var isCutOut: Bool { (start != recordedStart || end != recordedEnd) && end.map { $0 <= start } ?? false }

    /// Minutes that were an effort or may have been: a minute nobody measured counts, so that a training is never
    /// hidden for lack of data.
    func possibleEffortMinutes(reserve: HeartRateReserve?) -> Int {
        guard let end else { return StrapTrainings.Rules.effortMinutes }
        // A minute belongs to whatever its middle lies in.
        let minutes = (start + 29) / 60..<max((start + 29) / 60, (end + 29) / 60)
        guard let reserve else { return minutes.count }
        let heartRate = Statistics.minuteAverages(self.heartRate.filter(\.isHeartRate))
        let steps = Dictionary(grouping: self.steps) { $0.time / 60 }.mapValues { $0.reduce(0) { $0 + $1.value } }
        return minutes.count { minute in
            guard let bpm = heartRate[minute] else { return true }
            let isWalk = steps[minute, default: 0] >= DailyLoad.Rules.walkingSteps
            let limit = isWalk ? StrapTrainings.Rules.walkingEffortShare : StrapTrainings.Rules.effortShare
            return reserve.share(at: bpm) >= limit
        }
    }
}

/// A training in one or more records of the strap.
public struct StrapTraining: Equatable, Sendable {
    /// In order of time, never empty.
    public let records: [StrapActivity]
    /// Records of it the user cut off whole, in order of time. They count for nothing, but belong to the recording.
    public var cutOut: [StrapActivity] = []

    public var start: Int { records[0].start }
    /// Nil when it is not known; there is only one record then.
    public var end: Int? { records.compactMap(\.end).max() }
    public var recordedStart: Int { min(records[0].recordedStart, cutOut.first?.recordedStart ?? .max) }
    public var recordedEnd: Int? { (records + cutOut).compactMap(\.recordedEnd).max() }
    /// Between the records, when the strap saw no effort.
    public var pauses: [Range<Int>] {
        zip(records, records.dropFirst()).compactMap { record, next in
            record.end.flatMap { $0 < next.start ? $0..<next.start : nil }
        }
    }
    /// Without pauses.
    public var activeSeconds: Int? { end.map { $0 - start - pauses.reduce(0) { $0 + $1.count } } }
}

/// Finds trainings among the records of the strap, which starts one for almost any movement. The list and the
/// daily load both use it, so they never disagree on what was a training.
///
/// The thresholds were chosen on records of a real strap.
public struct StrapTrainings: Equatable, Sendable {
    public enum Rules {
        /// How long the strap waits before it ends a record of its own. All that time is inside the record.
        static let idleSeconds = 600
        /// Records at most this far apart are one training.
        static let longestPause = 20 * 60
        public static let minimumActiveSeconds = 15 * 60
        /// Moderate effort begins at this share of the heart-rate reserve (ACSM).
        static let effortShare = 0.4
        /// Walking alone reaches moderate effort, and a walk is not a training.
        static let walkingEffortShare = 0.5
        /// This many minutes of effort make a training.
        static let effortMinutes = 15
        /// A record with less at either end of a training is the way there or back.
        static let edgeEffortMinutes = 5
    }

    /// Oldest first.
    public let trainings: [StrapTraining]
    /// Records that are everyday movement, oldest first.
    public let hidden: [StrapActivity]

    public init(_ activities: [StrapActivity]) {
        var groups: [[StrapActivity]] = []
        for activity in activities.sorted(by: { $0.start < $1.start }) where !activity.isCutOut {
            if let group = groups.last, Self.belongs(activity, to: group) {
                groups[groups.count - 1].append(activity)
            } else {
                groups.append([activity])
            }
        }
        var trainings: [StrapTraining] = []
        var hidden: [StrapActivity] = []
        for group in groups {
            // One maximum and resting heart rate for the whole training, also past midnight.
            let reserve = group[0].reserve
            let records = group.map { (activity: $0, effort: $0.possibleEffortMinutes(reserve: reserve)) }
            func isCore(_ record: (activity: StrapActivity, effort: Int)) -> Bool {
                record.activity.sport != nil || record.activity.confirmation != nil
                    || record.effort >= Rules.edgeEffortMinutes
            }
            guard let first = records.firstIndex(where: isCore), let last = records.lastIndex(where: isCore) else {
                hidden += group
                continue
            }
            let core = records[first...last]
            let training = StrapTraining(records: core.map(\.activity))
            let isConfirmed = core.contains { $0.activity.confirmation != nil }
            let isLong = training.activeSeconds.map { $0 >= Rules.minimumActiveSeconds } ?? true
            // Someone chose the sport, so it was meant as a training, however easy.
            let isEffort =
                core.contains { $0.activity.sport != nil }
                || core.reduce(0) { $0 + $1.effort } >= Rules.effortMinutes
            if isConfirmed || isLong && isEffort {
                trainings.append(training)
                hidden += (records[..<first] + records[(last + 1)...]).map(\.activity)
            } else {
                hidden += group
            }
        }
        for activity in activities.sorted(by: { $0.recordedStart < $1.recordedStart }) where activity.isCutOut {
            // Every record of a training keeps the same window, so that it can be taken back as a whole.
            if let index = trainings.firstIndex(where: { $0.records.contains { $0.window == activity.window } }) {
                trainings[index].cutOut.append(activity)
            } else {
                hidden.append(activity)
            }
        }
        self.trainings = trainings
        self.hidden = hidden.sorted { $0.start < $1.start }
    }

    private static func belongs(_ activity: StrapActivity, to group: [StrapActivity]) -> Bool {
        guard activity.end != nil, group.allSatisfy({ $0.end != nil }), let end = group.compactMap(\.end).max(),
            activity.start - end <= Rules.longestPause
        else { return false }
        // Two kinds or sports someone chose are two trainings.
        if let kind = activity.confirmation?.kind, let other = group.lazy.compactMap(\.confirmation?.kind).first,
            kind != other
        {
            return false
        }
        let sport = group.lazy.compactMap(\.sport).first
        return activity.sport == nil || sport == nil || activity.sport == sport
    }
}
