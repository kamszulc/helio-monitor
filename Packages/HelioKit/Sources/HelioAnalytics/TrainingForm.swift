import Foundation

/// Fitness and fatigue: slow and fast averages of daily load (unstrap `calculations.md` §8).
public struct TrainingForm: Equatable, Sendable {
    public static let minimumDays = 7
    public static let historyDays = 90
    static let fitnessDays = 42.0
    static let fatigueDays = 7.0

    public let fitness: Double
    public let fatigue: Double
    /// Positive when rested compared with the usual load, negative after a heavier week.
    public var form: Double { fitness - fatigue }

    /// How things stand on the morning of `day`, from the worn days among the 90 before it. A day that was not
    /// worn changes nothing. Nil with fewer than 7 worn days. `loads` holds one load per day, in any order.
    public init?(before day: DayNumber, loads: [DailyLoad]) {
        let worn = Self.wornDays(before: day, loads: loads).sorted { $0.day < $1.day }.map(\.total)
        guard worn.count >= Self.minimumDays, let start = Statistics.mean(Array(worn.prefix(Self.minimumDays)))
        else { return nil }
        func average(over days: Double) -> Double {
            let weight = 1 - exp(-1 / days)
            return worn.reduce(start) { $0 + weight * ($1 - $0) }
        }
        fitness = average(over: Self.fitnessDays)
        fatigue = average(over: Self.fatigueDays)
    }

    /// Fatigue once `load` of the following day is in it. A day that is still going on can only add to it.
    func fatigue(after load: Double?) -> Double {
        fatigue + (1 - exp(-1 / Self.fatigueDays)) * max(0, (load ?? 0) - fatigue)
    }

    static func wornDays(before day: DayNumber, loads: [DailyLoad]) -> [DailyLoad] {
        loads.filter { $0.isWorn && $0.day < day && $0.day >= day - historyDays }
    }
}
