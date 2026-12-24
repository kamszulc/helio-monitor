import Foundation
import HelioDemo

/// Launch arguments for screenshots and tests: `-dane dobra-noc`, and `-dane-dzien 2026-12-10` for a fixed date.
/// Only in Debug: a Release build ignores them.
enum DemoLaunch {
    static func scenario(_ defaults: UserDefaults = .standard) -> DemoScenario? {
        #if DEBUG
            defaults.string(forKey: "dane").flatMap(DemoScenario.init)
        #else
            nil
        #endif
    }

    /// `-trening-tempo 10`: the heart rate of the sample workout climbs ten times as fast, through all zones in two
    /// minutes. The clock of the workout keeps its pace.
    static func workoutPace(_ defaults: UserDefaults = .standard) -> Duration {
        #if DEBUG
            .seconds(1) / max(1, defaults.integer(forKey: "trening-tempo"))
        #else
            .seconds(1)
        #endif
    }

    /// Breakfast time of the chosen day, or of today.
    static func now(_ defaults: UserDefaults = .standard, timeZone: TimeZone = .current) -> Date {
        var day: Date?
        #if DEBUG
            let style = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
            day = defaults.string(forKey: "dane-dzien").flatMap { try? style.parse($0) }
        #endif
        return DemoData.morning(of: day ?? .now, timeZone: timeZone)
    }
}
