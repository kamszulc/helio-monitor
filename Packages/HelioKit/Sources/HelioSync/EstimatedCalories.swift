import HelioAnalytics
import HelioProtocol
import HelioStore

extension HelioDatabase {
    /// How far back the heart rate limits and the fitness of a day without its own are taken from.
    private static var estimateReach: Int { 30 }

    /// Estimates for workouts of the phone, by the start of the recording. One is missing without its heart rate, the
    /// profile, or the maximum and resting heart rate of its day or of the weeks before.
    public func estimatedCalories(of workouts: [StoredPhoneWorkout]) async throws -> [Int: Int] {
        let days = workouts.map { DayNumber(rawValue: ($0.workout.startTime + $0.workout.utcOffset) / 86_400) }
        guard let first = days.min(), let last = days.max(), let profile = try await profile() else { return [:] }
        let range = CalendarDay(first - Self.estimateReach)...CalendarDay(last)
        let reserves: [CalendarDay: HeartRateReserve] = try await results(
            kind: DailyResults.Kind.reserve.rawValue, in: range, version: DailyResults.version)
        let fitness = try await vo2Max(in: range)

        func newest<Value>(_ values: [CalendarDay: Value], on day: DayNumber) -> Value? {
            let earliest = CalendarDay(day - Self.estimateReach)
            let latest = CalendarDay(day)
            return values.filter { $0.key >= earliest && $0.key <= latest }.max { $0.key < $1.key }?.value
        }

        var estimates: [Int: Int] = [:]
        for (stored, day) in zip(workouts, days) {
            let input = WorkoutInput(stored, heartRate: [])
            guard let average = stored.averageHeartRate, let reserve = newest(reserves, on: day) else { continue }
            estimates[stored.workout.startTime] = CalorieEstimate.kilocalories(
                activeSeconds: WorkoutFigures(input, maximum: nil).activeSeconds, averageHeartRate: average,
                reserve: reserve, person: VO2Max.Person(profile, year: CalendarDay(day).year),
                vo2Max: newest(fitness.compactMapValues(\.value), on: day).map(Double.init))
        }
        return estimates
    }
}
