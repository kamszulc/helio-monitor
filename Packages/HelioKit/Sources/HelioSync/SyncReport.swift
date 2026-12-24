import Foundation
import HelioProtocol
import HelioStore

/// How far a running sync is. Every type counts the same, although activity and per-second heart rate take longest.
public struct SyncProgress: Equatable, Sendable {
    /// The type being read; nil at the end.
    public let type: HistoryType?
    /// Types already dealt with, also those that failed.
    public let finishedTypes: Int
    public let typeCount: Int
    /// 0 to 1, judged by the time of the newest record read so far.
    public let typeFraction: Double

    public init(type: HistoryType?, finishedTypes: Int, typeCount: Int, typeFraction: Double) {
        self.type = type
        self.finishedTypes = finishedTypes
        self.typeCount = typeCount
        self.typeFraction = typeFraction
    }

    /// Of the whole sync, 0 to 1. Never goes back.
    public var fraction: Double {
        typeCount == 0 ? 1 : (Double(finishedTypes) + typeFraction) / Double(typeCount)
    }
}

/// Why one type could not be read to its end. What was read before is stored; the next sync goes on from there.
public enum SyncFailure: Error, Equatable, Sendable {
    /// `.refused(.fastRecharge)`: the strap is charging quickly and serves no history.
    case history(HistoryError)
    case strap(StrapError)
    /// The app does not understand the data. It is kept as it came and asked for again at the next sync.
    case unreadable(UnreadableHistory.Reason)
    /// Mostly the database: no space left, or the phone was not unlocked since it was turned on.
    case other
}

public struct SyncReport: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Read to the end. `unreadable` counts workout records that were passed over.
        case done(chunks: Int, unreadable: Int)
        case failed(SyncFailure)
    }

    /// Types the strap does not offer are not here. Workout details (type 6) belong to `.workoutSummary`.
    public let outcomes: [HistoryType: Outcome]
    /// False when the strap did not accept the time. The history is read anyway.
    public let isStrapClockSet: Bool

    public init(outcomes: [HistoryType: Outcome], isStrapClockSet: Bool) {
        self.outcomes = outcomes
        self.isStrapClockSet = isStrapClockSet
    }

    public var failures: [HistoryType: SyncFailure] {
        outcomes.compactMapValues { if case .failed(let failure) = $0 { failure } else { nil } }
    }

    /// Everything the strap offers was read to its end.
    public var isComplete: Bool { failures.isEmpty }
}

extension HistoryType {
    /// Not a type of the strap: `sync_state` keeps the last complete sync under it.
    package static let wholeSync = HistoryType(rawValue: 0)
}

extension HelioDatabase {
    /// When a sync last read every type to its end. For one type see `syncStates()`.
    public func lastCompleteSync() async throws -> Date? { try await syncStates()[.wholeSync]?.lastSuccess }
}
