import HelioLanguage

/// What someone trained. Raw values are stored in the database.
public enum WorkoutKind: String, CaseIterable, Codable, Sendable {
    case bjj
    case gym
    /// A workout at home.
    case home
    case running
    case cycling
    case other

    public var title: String {
        switch self {
        case .bjj: localized(.Workouts.kindBjj)
        case .gym: localized(.Workouts.kindGym)
        case .home: localized(.Workouts.kindHome)
        case .running: localized(.Workouts.kindRunning)
        case .cycling: localized(.Workouts.kindCycling)
        case .other: localized(.Workouts.kindOther)
        }
    }

    /// The kind a sport of the strap stands for. Nil for sports that leave it open, and for ones nobody knows.
    public init?(sport: Int) {
        switch sport {
        case 1, 2, 11: self = .running
        case 4, 8, 143: self = .cycling
        // Core, strength, cross training, hybrid.
        case 50, 52, 130, 226: self = .gym
        // Free training, fitness at home or in a club, HIIT: could be anywhere.
        case 5, 16, 24, 49, WorkoutSport.detectedActivity: return nil
        default:
            guard WorkoutSport.isKnown(sport), WorkoutSport.zeppNumber(of: sport) == nil else { return nil }
            self = .other
        }
    }
}

/// A kind of a workout and who said so.
public struct WorkoutKindLabel: Equatable, Sendable {
    /// From the most to the least certain. Raw values are stored in the database.
    public enum Source: String, CaseIterable, Sendable {
        /// Chosen by the user.
        case manual
        /// The sport the strap recorded. Worked out on reading, never stored.
        case sport
        /// The place it was at, one the user has added.
        case place
        /// The hour it started at, only for historical trainings.
        case hour
        /// The hour too, from before the hours were a setting. Kept as it was, never worked out again.
        case hourBeforeRules = "hour_before_rules"

        public var name: String {
            switch self {
            case .manual: localized(.Workouts.sourceManual)
            case .sport: localized(.Workouts.sourceSport)
            case .place: localized(.Workouts.sourcePlace)
            case .hour, .hourBeforeRules: localized(.Workouts.sourceHour)
            }
        }
    }

    /// Nil only when the user chose to leave the workout without one.
    public let kind: WorkoutKind?
    public let source: Source

    public init(_ kind: WorkoutKind?, _ source: Source) {
        self.kind = kind
        self.source = source
    }

    /// Nil when the sport does not tell.
    public init?(sport: Int) {
        guard let kind = WorkoutKind(sport: sport) else { return nil }
        self.init(kind, .sport)
    }

    /// The one that counts: of the most certain source, and of two from there the first.
    public static func best(_ labels: [WorkoutKindLabel]) -> WorkoutKindLabel? {
        Source.allCases.lazy.compactMap { source in labels.first { $0.source == source } }.first
    }
}
