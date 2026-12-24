import HelioAnalytics
import HelioProtocol
import HelioStore

extension WorkoutInput {
    /// A finished workout recorded by the phone, or the part of it the user kept.
    public init(_ workout: StoredPhoneWorkout, heartRate: [PhoneWorkout.HeartRate]) {
        self.init(
            start: workout.start, end: workout.end, pauses: workout.workout.pauses,
            heartRate: heartRate.map(Sample.init))
    }
}

extension WorkoutRecording {
    /// One that was not ended, for example because the app was.
    public init(_ workout: PhoneWorkout, heartRate: [PhoneWorkout.HeartRate]) {
        self.init(
            start: workout.startTime, pauses: workout.pauses, pausedSince: workout.pausedSince,
            heartRate: heartRate.map(Sample.init))
    }
}

extension Sample {
    init(_ reading: PhoneWorkout.HeartRate) { self.init(time: reading.time, value: Double(reading.bpm)) }
}

extension HelioDatabase {
    /// How far back measured peaks and the strap's own maximum are read. `MaximumHeartRate` uses less of it.
    private static let maximumHistory = 365

    /// The maximum heart rate for a workout on `day`, chosen as for the daily load. Nil when nobody knows it.
    public func maximumHeartRate(on day: CalendarDay) async throws -> MaximumHeartRate? {
        let days = CalendarDay(DayNumber(day) - Self.maximumHistory)...day
        let profile = try await profile()
        let peaks: [CalendarDay: Double] = try await results(
            kind: DailyResults.Kind.peak.rawValue, in: days, version: DailyResults.version)
        let strapValue = try await workouts(in: days).compactMap { $0.effect?.userMaximumHeartRate }.last
        return MaximumHeartRate(
            tested: profile?.maximumHeartRate, age: profile?.age(in: day.year), strapValue: strapValue,
            observedPeak: MaximumHeartRate.observedPeak(
                on: DayNumber(day),
                dayPeaks: Dictionary(uniqueKeysWithValues: peaks.map { (DayNumber($0), $1) })))
    }
}
