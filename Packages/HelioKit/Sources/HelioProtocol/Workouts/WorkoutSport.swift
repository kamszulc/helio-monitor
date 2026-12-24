import Foundation
import HelioLanguage

/// Names of Zepp's sport ids. The ids come from unstrap's `Workouts.kt` (app module, same commit as
/// third_party/unstrap, MIT).
public enum WorkoutSport {
    /// Movement the strap recorded by itself, without anyone starting a workout.
    public static let detectedActivity = 223

    /// "Trening", "Workout" for an id that is not on the list.
    public static func name(for sportType: Int) -> String {
        localized(names[sportType] ?? .Workouts.sportUnknown)
    }

    public static func isKnown(_ sportType: Int) -> Bool { names[sportType] != nil }

    /// The id for a sport of a Zepp account export, whose numbers are not all those of the strap.
    ///
    /// Zepp publishes no list, so this one is from people who described their exports.
    /// Numbers of which nobody is sure say nothing about the kind, but `zeppNumber(of:)` still tells them.
    public static func id(fromZepp number: Int) -> Int {
        switch number {
        case 1: 1
        case 6: walkOrSwim
        case 9: 4
        case 13: 11
        case 16: 16
        case 22: 18
        // From here on every number that was described is the strap's.
        case 24... where isKnown(number): number
        default: firstZeppNumber + max(0, number)
        }
    }

    /// The number in the export, for a sport nobody is sure of. Nil for any other.
    public static func zeppNumber(of sportType: Int) -> Int? {
        sportType >= firstZeppNumber ? sportType - firstZeppNumber : nil
    }

    private static let firstZeppNumber = 100_000
    /// Descriptions of exports do not agree which of the two it is.
    private static let walkOrSwim = firstZeppNumber + 6

    private static let names: [Int: LocalizedStringResource] = [
        walkOrSwim: .Workouts.sportWalkOrSwim,
        1: .Workouts.sportOutdoorRun,
        2: .Workouts.sportTreadmill,
        3: .Workouts.sportWalk,
        4: .Workouts.sportOutdoorCycling,
        5: .Workouts.sportFree,
        6: .Workouts.sportPoolSwim,
        7: .Workouts.sportOpenWaterSwim,
        8: .Workouts.sportIndoorCycling,
        9: .Workouts.sportElliptical,
        10: .Workouts.sportClimbing,
        11: .Workouts.sportTrailRun,
        12: .Workouts.sportSkiing,
        15: .Workouts.sportHiking,
        16: .Workouts.sportFree,
        17: .Workouts.sportTennis,
        18: .Workouts.sportSoccer,
        21: .Workouts.sportJumpRope,
        23: .Workouts.sportRowingMachine,
        24: .Workouts.sportFitness,
        40: .Workouts.sportIndoorWalk,
        49: .Workouts.sportHiit,
        50: .Workouts.sportCore,
        51: .Workouts.sportMixedAerobics,
        52: .Workouts.sportStrength,
        53: .Workouts.sportStretching,
        55: .Workouts.sportFlexibility,
        57: .Workouts.sportStep,
        58: .Workouts.sportStepper,
        60: .Workouts.sportYoga,
        61: .Workouts.sportPilates,
        70: .Workouts.sportRockClimbing,
        76: .Workouts.sportDance,
        83: .Workouts.sportGolf,
        85: .Workouts.sportBasketball,
        88: .Workouts.sportVolleyball,
        89: .Workouts.sportTableTennis,
        92: .Workouts.sportBadminton,
        97: .Workouts.sportBoxing,
        108: .Workouts.sportStairs,
        109: .Workouts.sportAerobics,
        130: .Workouts.sportCrossTraining,
        143: .Workouts.sportSpinning,
        191: .Workouts.sportSoccer,
        204: .Workouts.sportPickleball,
        205: .Workouts.sportPadel,
        215: .Workouts.sportDogWalk,
        216: .Workouts.sportPadel,
        222: .Workouts.sportHyrox,
        detectedActivity: .Workouts.sportActivity,
        224: .Workouts.sportMountainHiking,
        225: .Workouts.sportRucking,
        226: .Workouts.sportHybrid,
        227: .Workouts.sportPickleball,
    ]
}
