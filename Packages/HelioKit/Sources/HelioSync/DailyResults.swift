import Foundation
import HelioAnalytics
import HelioProtocol
import HelioStore

/// What is kept in the database for each day, next to the records it was worked out from.
enum DailyResults {
    /// Raise it when a formula, a threshold or a stored type in HelioAnalytics changes: everything is then worked
    /// out again.
    static let version = 3

    enum Kind: String {
        case night, load
        /// The highest confirmed heart rate, for the maximum heart rate of later days.
        case peak = "heart_rate_peak"
        /// The maximum and resting heart rate the load was counted with; trainings are told from walks with it.
        case reserve = "heart_rate_reserve"
        /// Every day up to the last update has one, so it also tells which days are done.
        case recovery
        case sleepScore = "sleep_score"
        case readiness = "training_readiness"
        case energy
        /// What energy of the next day starts with.
        case energyState = "energy_state"
        /// Calm stress readings, for the stress threshold of later days.
        case calmStress = "calm_stress"
        case loadFocus = "load_focus"
        case vo2Max = "vo2_max"
    }
}

extension HelioDatabase {
    /// Works out nights, training loads, recovery and the scores of the Today screen for every day that has no current result, up to today.
    ///
    /// `StrapSync.run` does it after a sync. Call it also at launch, after a sync that threw and after the profile
    /// changed. When nothing is missing it costs next to nothing.
    ///
    /// - Parameter timeZone: Only decides which day is today.
    public func updateDailyResults(now: Date = .now, timeZone: TimeZone = .current) async throws {
        let today = CalendarDay(epochSeconds: Int(now.timeIntervalSince1970), timeZone: timeZone)
        try await updateResults { try $0.updateDailyResults(today: today) }
    }

    /// A day that is missing was not worked out yet. One without a score says why.
    public func recoveries(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: Recovery] {
        try await results(kind: DailyResults.Kind.recovery.rawValue, in: days, version: DailyResults.version)
    }

    /// A day without a main sleep is missing.
    public func nights(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: Night] {
        try await results(kind: DailyResults.Kind.night.rawValue, in: days, version: DailyResults.version)
    }

    /// A day is missing without heart rate, and while the maximum or the resting heart rate is not known.
    public func dailyLoads(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: DailyLoad] {
        try await results(kind: DailyResults.Kind.load.rawValue, in: days, version: DailyResults.version)
    }

    // Each of these is there for every day that was worked out. One without a value says why.

    public func sleepScores(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: SleepScore] {
        try await results(kind: DailyResults.Kind.sleepScore.rawValue, in: days, version: DailyResults.version)
    }

    public func trainingReadiness(
        in days: ClosedRange<CalendarDay>
    ) async throws -> [CalendarDay: TrainingReadiness] {
        try await results(kind: DailyResults.Kind.readiness.rawValue, in: days, version: DailyResults.version)
    }

    public func energies(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: Energy] {
        try await results(kind: DailyResults.Kind.energy.rawValue, in: days, version: DailyResults.version)
    }

    public func loadFocuses(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: LoadFocus] {
        try await results(kind: DailyResults.Kind.loadFocus.rawValue, in: days, version: DailyResults.version)
    }

    public func vo2Max(in days: ClosedRange<CalendarDay>) async throws -> [CalendarDay: VO2Max] {
        try await results(kind: DailyResults.Kind.vo2Max.rawValue, in: days, version: DailyResults.version)
    }
}

extension ResultsUpdate {
    fileprivate func updateDailyResults(today: CalendarDay) throws {
        guard let firstDay = try firstDay(), firstDay <= today else { return }
        let first = DayNumber(firstDay)
        let last = DayNumber(today)
        let done = try resultDays(kind: DailyResults.Kind.recovery.rawValue, version: DailyResults.version)
        // New data removes the results of its day and all later ones, so everything before the first gap is current.
        guard
            let open = (first.rawValue...last.rawValue).lazy.map(DayNumber.init(rawValue:))
                .first(where: { !done.contains(CalendarDay($0)) })
        else { return }
        // A night belongs to the day it ended on, but it may change which minutes of the evening before were awake.
        let start = max(first, open - 1)

        let profile = try profile()
        let sleep = Dictionary(
            uniqueKeysWithValues: try self.sleep(in: CalendarDay(start - SleepDebt.nights)...CalendarDay(last + 1))
                .map { (DayNumber($0.day), $0) })
        var nights: [Night] = try stored(.night, before: start, from: first).sorted { $0.key < $1.key }.map(\.value)
        var loads: [DailyLoad] = try stored(.load, before: start, from: first).sorted { $0.key < $1.key }.map(\.value)
        var peaks: [DayNumber: Double] = try stored(.peak, before: start, from: first)
        var reserves: [DayNumber: HeartRateReserve] = try stored(.reserve, before: start, from: first)
        let resting = try daily(.restingHeartRate, in: firstDay...today, \.average)
        let strapPeaks = try daily(.dailyMaxHeartRate, in: firstDay...today, \.maximum)
        let strapWorkouts = try workouts(in: firstDay...today)
        let strapMaximums = strapWorkouts.compactMap { workout in
            workout.effect?.userMaximumHeartRate.map { (time: workout.summary.startTime, value: $0) }
        }

        let importedMinutes = Dictionary(
            uniqueKeysWithValues: try importedHeartRateMinutes(in: CalendarDay(start)...today)
                .map { (DayNumber($0), $1) })
        // Days on which most of the heart rate is from an import.
        var imported: Set<DayNumber> = []

        var inputs: [DayNumber: DayInput] = [:]
        var withoutMaximum: Set<DayNumber> = []
        for number in start.rawValue...last.rawValue {
            let day = DayNumber(rawValue: number)
            if let input = try sleep[day].flatMap(nightInput) {
                let night = Night(input)
                nights.append(night)
                try save(night, .night, on: day)
            }
            guard let input = try dayInput(day, sleep: [sleep[day], sleep[day + 1]].compactMap(\.self)) else {
                continue
            }
            if let minutes = importedMinutes[day], minutes * 2 > input.heartRate.count { imported.insert(day) }
            let strapPeak = strapPeaks[day].map { Int($0) }
            if let peak = MaximumHeartRate.dayPeak(heartRate: input.heartRate, strapMaximum: strapPeak) {
                peaks[day] = peak
                try save(peak, .peak, on: day)
            }
            let maximum = MaximumHeartRate(
                tested: profile?.maximumHeartRate, age: profile?.age(in: CalendarDay(day).year),
                strapValue: strapMaximums.last { $0.time < input.time.upperBound }?.value,
                observedPeak: MaximumHeartRate.observedPeak(on: day, dayPeaks: peaks))
            if maximum == nil { withoutMaximum.insert(day) }
            guard let maximum,
                let restingRate = DaytimeRestingHeartRate.value(on: day, daily: resting, nights: nights),
                let reserve = HeartRateReserve(resting: restingRate, maximum: maximum, sex: profile?.analyticsSex)
            else { continue }
            reserves[day] = reserve
            try save(reserve, .reserve, on: day)
            if imported.contains(day), input.heartRate.count < DailyLoad.Rules.minimumHeartRateMinutes {
                // A reading every few minutes would make the load several times too small.
                continue
            }
            let whole = try addingWorkouts(to: input, reserves: reserves)
            // Without stress the energy would stay too high.
            if !imported.contains(day) { inputs[day] = whole }
            guard let load = DailyLoad(whole, reserve: reserve) else { continue }
            loads.append(load)
            try save(load, .load, on: day)
        }

        let sleepNeed = SleepNeed.minutes(age: profile?.age(in: today.year), chosen: profile?.sleepNeedMinutes)
        let history = RecoveryHistory(
            nights: nights, naps: sleep.compactMapValues(\.napMinutes), loads: loads, sleepNeed: sleepNeed)
        let nightByDay = Dictionary(uniqueKeysWithValues: nights.map { ($0.day, $0) })
        let readings = strapWorkouts.compactMap(VO2Max.Reading.init)
        var energy = EnergyHistory(
            state: try stored(.energyState, before: start, from: max(first, start - 1)).values.first,
            calmStress: try stored(.calmStress, before: start, from: max(first, start - Energy.Rules.thresholdDays)))
        var recoveries: [DayNumber: Recovery] = [:]
        for number in start.rawValue...last.rawValue {
            let day = DayNumber(rawValue: number)
            let recovery = history.recovery(on: day)
            recoveries[day] = recovery
            // The day before the first open one keeps its recovery: nothing of its evening is in it.
            if day >= open { try save(recovery, .recovery, on: day) }
        }
        for number in start.rawValue...last.rawValue {
            let day = DayNumber(rawValue: number)
            guard let recovery = recoveries[day] else { continue }
            let input = inputs[day]
            let hasMaximum = !withoutMaximum.contains(day)
            try save(SleepScore(on: day, night: nightByDay[day], need: sleepNeed), .sleepScore, on: day)
            try save(
                TrainingReadiness(
                    recovery, loads: loads, at: input?.heartRate.map(\.time).max() ?? nightByDay[day]?.sleepEnd,
                    hasMaximumHeartRate: hasMaximum), .readiness, on: day)
            try save(LoadFocus(on: day, loads: loads, hasMaximumHeartRate: hasMaximum), .loadFocus, on: day)
            try save(
                VO2Max(
                    on: day, readings: readings, person: VO2Max.Person(profile, year: CalendarDay(day).year),
                    nights: nights, loads: loads), .vo2Max, on: day)

            if let input, let reserve = reserves[day] {
                let sleeps = [day, day + 1].flatMap { morning in
                    sleep[morning]?.energySleeps(night: nightByDay[morning], recovery: recoveries[morning]) ?? []
                }
                try save(
                    energy.next(input, reserve: reserve, stress: try stress(for: input), sleeps: sleeps),
                    .energy, on: day)
                try save(energy.calmStress[day] ?? [], .calmStress, on: day)
            } else {
                // Without a maximum, or before the first resting heart rate, which comes with the first night.
                let reason: Energy.Withheld =
                    try imported.contains(day)
                    ? .imported : !hasHeartRate(on: day) ? .notWorn : hasMaximum ? .noSleepYet : .noMaximumHeartRate
                try save(Energy(on: day, withheld: reason), .energy, on: day)
            }
            if let state = energy.state { try save(state, .energyState, on: day) }
        }
    }

    private func hasHeartRate(on day: DayNumber) throws -> Bool {
        guard let time = try timeRange(of: CalendarDay(day)) else { return false }
        return try records(.activity, in: time).contains { $0.heartRate != nil }
    }

    private func daily(
        _ metric: Metric, in days: ClosedRange<CalendarDay>, _ value: (DailySummary) -> Double
    ) throws -> [DayNumber: Double] {
        Dictionary(
            uniqueKeysWithValues: try dailySummaries(of: metric, in: days).map { (DayNumber($0.day), value($0)) })
    }

    private func save(_ value: some Encodable, _ kind: DailyResults.Kind, on day: DayNumber) throws {
        try save(value, kind: kind.rawValue, on: CalendarDay(day), version: DailyResults.version)
    }

    private func stored<Value: Decodable>(
        _ kind: DailyResults.Kind, before day: DayNumber, from first: DayNumber
    ) throws -> [DayNumber: Value] {
        guard first < day else { return [:] }
        let days = CalendarDay(first)...CalendarDay(day - 1)
        let results: [CalendarDay: Value] = try results(kind: kind.rawValue, in: days, version: DailyResults.version)
        return Dictionary(uniqueKeysWithValues: results.map { (DayNumber($0), $1) })
    }
}

/// Hands energy on from day to day.
private struct EnergyHistory {
    var state: EnergyState?
    var calmStress: [DayNumber: [Int]]

    mutating func next(
        _ input: DayInput, reserve: HeartRateReserve, stress: [Sample], sleeps: [EnergySleep]
    ) -> Energy {
        let recent = calmStress.filter { $0.key < input.day && $0.key >= input.day - Energy.Rules.thresholdDays }
        let result = Energy.calculate(
            EnergyInput(
                day: input, stress: stress, sleeps: sleeps, reserve: reserve, calmStress: Array(recent.values)),
            after: state)
        state = result.state
        calmStress[input.day] = result.calmStress
        return result.energy
    }
}
