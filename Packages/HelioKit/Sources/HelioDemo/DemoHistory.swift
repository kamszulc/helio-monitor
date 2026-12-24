import Foundation
import HelioProtocol
import HelioStore

/// Everything a sync would have read from the strap, in the types of the real parsers.
struct DemoHistory: Equatable, Sendable {
    /// More than the 90 days of the trends: a full score looks 60 nights back.
    static let longHistoryDays = 125
    static let twoYearsDays = 730
    /// Without the strap in `twoYears`: at least one calendar month is empty.
    static let longBreak = 330...400
    /// A few days of higher temperature and heart rate, so trends show something unusual.
    static let illDays = 38...40
    /// How much earlier than `now` the last sync was, in seconds.
    static let syncAge = 6 * 60
    static let staleDays = 3

    private(set) var activity: [ActivityMinute] = []
    private(set) var sleep: [SleepRecord] = []
    private(set) var secondHeartRate: [SecondHeartRate] = []
    private(set) var hrvRMSSD: [HRVSample] = []
    private(set) var hrvSDNN: [HRVSample] = []
    private(set) var restingHeartRate: [DailyHeartRate] = []
    private(set) var dailyMaxHeartRate: [DailyHeartRate] = []
    private(set) var spo2: [SpO2Reading] = []
    private(set) var sleepSpO2: [SleepSpO2Sample] = []
    private(set) var stress: [StressSample] = []
    private(set) var skinTemperature: [SkinTemperatureMinute] = []
    private(set) var breathRate: [BreathRateSample] = []
    private(set) var workouts: [StrapWorkout] = []
    private(set) var effects: [WorkoutEffect] = []
    private(set) var recoveries: [WorkoutRecovery] = []
    /// Starts of the records of trainings the user has named BJJ. The strap does not know their sport.
    private(set) var namedBJJ: [[Int]] = []
    /// Trainings the user has marked, by the starts of their records. The rest have no mark.
    private(set) var companies: [WorkoutCompany: [[Int]]] = [:]
    /// Where the phone was during some of the others. The rest have a kind from the hour, or none.
    private(set) var stays: [Stay] = []
    /// Nothing is newer than this.
    let lastSync: Int

    private let scenario: DemoScenario
    private let seed: UInt64
    private let timeZone: TimeZone
    private let maximumHeartRate: Int
    /// When the strap was first put on.
    private let firstWorn: Int
    /// The strap was off or its battery empty: no records at all.
    private let gaps: [Range<Int>]

    init(scenario: DemoScenario, seed: UInt64, now: Date, timeZone: TimeZone, maximumHeartRate: Int) {
        self.scenario = scenario
        self.seed = seed
        self.timeZone = timeZone
        self.maximumHeartRate = maximumHeartRate
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = Int(now.timeIntervalSince1970)
        let today = CalendarDay(epochSeconds: time, timeZone: timeZone)
        let length =
            switch scenario {
            case .firstDay: 1
            case .fiveNights: 5
            case .goodNight, .weakNight, .missingData, .staleSync: Self.longHistoryDays
            case .twoYears: Self.twoYearsDays
            }
        // Oldest first, and tomorrow, whose night may begin tonight.
        let days = (-1...length).reversed().map {
            DemoDay(back: $0, today: today, calendar: calendar, scenario: scenario, seed: seed)
        }
        func day(_ back: Int) -> DemoDay { days[length - back] }

        lastSync = scenario == .staleSync ? day(Self.staleDays).midnight + 21 * 3600 : time - Self.syncAge
        firstWorn = scenario == .firstDay ? time - 100 * 60 : day(length).midnight + 20 * 3600
        var gaps: [Range<Int>] = []
        if scenario.hasLongHistory {
            gaps.append(day(57).midnight + 10 * 3600..<day(54).midnight + 19 * 3600)
            gaps.append(day(6).midnight + 21 * 3600..<day(5).midnight + 9 * 3600)
        }
        if scenario == .missingData { gaps.append(day(2).midnight + 21 * 3600..<day(0).sleepStart - 600) }
        if scenario == .twoYears {
            gaps.append(
                day(Self.longBreak.upperBound).midnight + 10 * 3600..<day(Self.longBreak.lowerBound).midnight + 19
                    * 3600
            )
        }
        self.gaps = gaps

        for (day, next) in zip(days, days.dropFirst()) {
            addMinutes(of: day, next: next)
            addNight(day)
            for workout in day.workouts { addWorkout(workout, on: day) }
            if day.workouts.count > 1, let first = day.workouts.first, let last = day.workouts.last {
                func stay(at coordinate: Coordinate) -> Stay {
                    Stay(coordinate: coordinate, accuracy: 20, arrival: first.start - 600, departure: last.end + 900)
                }
                switch day.back / 14 % 3 {
                case 1: namedBJJ.append(day.workouts.map(\.start))
                case 2: stays.append(stay(at: DemoData.home))
                default: if day.back < 14 { stays.append(stay(at: DemoData.club)) }
                }
            }
            // Only what is on the list by itself can be marked: neither the stairs nor the easy ones at home.
            let isListed =
                day.workouts.count > 1
                ? day.back / 14 % 3 != 2 : day.workouts.first.map { $0.sport != WorkoutSport.detectedActivity } ?? false
            if isListed, let company: WorkoutCompany = [1: .alone, 3: .partner][day.back % 7] {
                companies[company, default: []].append(day.workouts.map(\.start))
            }
            addTotals(of: day)
        }
        addSeconds(resting: day(0).restingHeartRate)
    }

    // MARK: - Pieces of a day

    private func isRecorded(_ time: Int) -> Bool {
        time >= firstWorn && time < lastSync && !gaps.contains { $0.contains(time) }
    }

    private func isRecorded(_ range: Range<Int>) -> Bool {
        range.lowerBound >= firstWorn && range.upperBound <= lastSync && !gaps.contains { $0.overlaps(range) }
    }

    private func utcOffset(_ time: Int) -> Int {
        timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(time)))
    }

    private func random(_ stream: DemoRandom.Stream, _ day: DemoDay) -> DemoRandom {
        DemoRandom(seed: seed, stream: stream, index: day.back)
    }

    private mutating func addMinutes(of day: DemoDay, next: DemoDay) {
        var random = random(.minutes, day)
        var stressRandom = self.random(.stress, day)
        var temperatureRandom = self.random(.temperature, day)
        var oxygenRandom = self.random(.oxygen, day)
        var drift = 0.0
        for (index, time) in stride(from: day.midnight, to: day.nextMidnight, by: 60).enumerated() {
            // Drawn for every minute, recorded or not, so a gap does not change the rest of the day.
            drift = 0.93 * drift + random.noise(1.3)
            let (chance, amount, jitter) = (random.unit(), random.unit(), random.noise(1.2))
            let (stressNoise, temperatureNoise) = (stressRandom.noise(5), temperatureRandom.noise(0.08))
            let oxygenNoise = oxygenRandom.noise(0.6)
            guard isRecorded(time) else { continue }

            if day.charging?.contains(time) ?? false {
                activity.append(minute(time, .charging, heartRate: nil, steps: nil))
                continue
            }
            let night = [day, next].first { $0.sleep.contains(time) }
            if let night {
                let stage = night.stages.last { $0.start <= time }?.kind
                let kind: ActivityMinute.Kind =
                    switch stage {
                    case .rem: .remSleep
                    case .awake: .still
                    case .light, .deep, nil: .nonREMSleep
                    }
                let raised = stage == .awake ? 7 : stage == .rem ? 1.5 : 0
                activity.append(
                    minute(time, kind, heartRate: night.nightHeartRate(at: time) + raised + jitter * 0.6, steps: 0))
                if hasTemperature(night) {
                    skinTemperature.append(
                        SkinTemperatureMinute(
                            time: time, skinCelsius: rounded(night.skinTemperature + temperatureNoise),
                            ambientCelsius: rounded(night.skinTemperature - 3 + temperatureNoise)))
                }
                continue
            }

            let isWalking = day.walks.contains { $0.contains(time) }
            let isResting = day.nap?.contains(time) ?? false
            var heartRate = day.restingHeartRate + 16 + drift + 0.5 * day.tension + jitter
            var steps = chance < 0.16 ? 4 + Int(amount * 34) : 0
            var kind = ActivityMinute.Kind.still
            if isWalking {
                (heartRate, steps, kind) = (heartRate + 24, 92 + Int(amount * 24), .walking)
            } else if isResting {
                (heartRate, steps, kind) = (day.restingHeartRate + 5 + jitter, 0, .nonREMSleep)
            }
            if let workout = day.workouts.last(where: { $0.start <= time }), time < workout.end + 30 * 60 {
                heartRate = workoutHeartRate(day, workout, at: time + 30)
                if time < workout.end, workout.sport == 1 { (steps, kind) = (158 + Int(amount * 12), .running) }
            }
            // Now and then the sensor loses the pulse for a minute.
            activity.append(minute(time, kind, heartRate: chance > 0.985 ? nil : heartRate, steps: steps))

            let isTraining = day.workouts.contains { time >= $0.start && time <= $0.end }
            if index % 5 == 0, !isWalking, !isResting, !isTraining {
                let level = 27 + day.tension + 1.6 * drift + stressNoise
                stress.append(StressSample(time: time, stress: min(95, max(4, Int(level))), isAllDay: true))
                skinTemperature.append(
                    SkinTemperatureMinute(
                        time: time, skinCelsius: rounded(32.6 + 0.05 * drift + temperatureNoise),
                        ambientCelsius: rounded(28.4 + temperatureNoise)))
            }
            if index % 120 == 45, hasOxygen(day) {
                spo2.append(
                    SpO2Reading(
                        time: time, percent: percent(day.oxygen + 0.5 + oxygenNoise), isAutomatic: true,
                        precedingSamples: []))
            }
        }
    }

    private mutating func addNight(_ day: DemoDay) {
        let written = day.sleepEnd + 600
        let hasNight = isRecorded(day.sleepStart..<written)
        let nap = day.nap.flatMap { isRecorded($0.lowerBound..<$0.upperBound + 600) ? $0 : nil }
        if hasNight || scenario == .missingData && day.back == 1 {
            // Of the last missing night the strap still had this one number.
            restingHeartRate.append(
                DailyHeartRate(
                    time: written - 60, utcOffset: utcOffset(written),
                    heartRate: Int(day.restingHeartRate.rounded()) + 4))
        }
        guard hasNight || nap != nil else { return }
        func minutes(_ kind: SleepStage.Kind) -> Int {
            day.stages.filter { $0.kind == kind }.reduce(0) { $0 + $1.end - $1.start } / 60
        }
        let heartRates = stride(from: day.sleepStart, to: day.sleepEnd, by: 60).map(day.nightHeartRate(at:))
        let main = SleepRecord.MainSleep(
            start: day.sleepStart, end: day.sleepEnd, onBed: day.sleepStart - 12 * 60, offBed: day.sleepEnd + 5 * 60,
            stages: day.stages, averageHeartRate: Int(heartRates.reduce(0, +) / Double(max(1, heartRates.count))),
            score: hasStrapScores(day) ? day.sleepScore : nil, remMinutes: minutes(.rem), lightMinutes: minutes(.light),
            deepMinutes: minutes(.deep), awakeMinutes: minutes(.awake))
        sleep.append(
            SleepRecord(
                time: nap.map { $0.upperBound + 600 } ?? written, day: day.day, belongTime: day.midnight, version: 1,
                mainSleep: hasNight ? main : nil,
                naps: nap.map { nap in
                    let stage = SleepStage(kind: .light, start: nap.lowerBound, end: nap.upperBound)
                    return [SleepRecord.Nap(stages: [stage], start: nap.lowerBound, end: nap.upperBound)]
                } ?? []))
        guard hasNight else { return }

        var (hrv, breathing, oxygen) = (random(.hrv, day), random(.breathing, day), random(.oxygen, day))
        for (index, time) in stride(from: day.sleepStart + 300, to: day.sleepEnd, by: 300).enumerated() {
            let offset = utcOffset(time)
            if hasHRV(day) {
                let value = day.hrv * exp(hrv.noise(0.16))
                hrvRMSSD.append(HRVSample(time: time, utcOffset: offset, milliseconds: rounded(value)))
                if index % 6 == 0 {
                    hrvSDNN.append(HRVSample(time: time, utcOffset: offset, milliseconds: rounded(value * 1.35)))
                }
            }
            if index % 2 == 0 {
                breathRate.append(
                    BreathRateSample(
                        time: time, utcOffset: offset,
                        breathsPerMinute: Int((day.breathing + breathing.noise(0.8)).rounded()),
                        rawSignalToNoise: 0, rawChannel: 0))
            }
            if index % 6 == 3, hasOxygen(day) {
                sleepSpO2.append(
                    SleepSpO2Sample(
                        time: time, percent: percent(day.oxygen + oxygen.noise(0.8)), rawDuration: 30, rawDetails: []))
            }
        }
    }

    private mutating func addWorkout(_ workout: DemoDay.Workout, on day: DemoDay) {
        let end = workout.end + workout.idleSeconds + WorkoutDetail.recoveryTail
        guard isRecorded(workout.start..<end) else { return }
        // Every 5 seconds: the longest step that still counts as uninterrupted when zone times are added up.
        let heartRate = stride(from: workout.start, through: end, by: 5).map { time in
            WorkoutDetail.HeartRate(
                time: time * 1000, bpm: Int(workoutHeartRate(day, workout, at: time).rounded()))
        }
        let during = heartRate.filter { $0.time < workout.end * 1000 }.map(\.bpm)
        let average = during.reduce(0, +) / max(1, during.count)
        let minutes = workout.seconds / 60
        let load = Double(minutes * (average - 80)) / 38
        let effect = min(5, 1 + load / 42)
        let effectRounded = (effect * 10).rounded() / 10
        workouts.append(
            StrapWorkout(
                summary: WorkoutSummary(
                    startTime: workout.start, utcOffset: utcOffset(workout.start), sportType: workout.sport,
                    sportSubtype: nil, totalSeconds: workout.seconds, exerciseSeconds: workout.seconds,
                    calories: minutes * (average - 60) / 9, averageHeartRate: average,
                    maximumHeartRate: during.max(), minimumHeartRate: during.min(),
                    aerobicTrainingEffect: effectRounded, anaerobicTrainingEffect: nil, trainingLoad: Int(load),
                    vo2Max: workout.sport == 1 && scenario != .missingData ? 46 : nil,
                    steps: workout.sport == 1 ? minutes * 163 : nil),
                detail: WorkoutDetail(heartRate: heartRate, events: []), detailRetryCursor: nil))
        guard workout.sport != WorkoutSport.detectedActivity else { return }
        effects.append(
            WorkoutEffect(
                endTime: workout.end, userMaximumHeartRate: maximumHeartRate, epoc: nil,
                vo2Max: workout.sport == 1 && scenario != .missingData ? 46 : nil, aerobicTrainingEffect: effectRounded,
                anaerobicTrainingEffect: nil, recoveryMinutes: Int(load * 14), weeklyTrainingLoad: nil,
                monthlyTrainingLoad: nil, optimalTrainingLoad: nil, lastValidVO2Max: scenario != .missingData ? 46 : nil
            ))
        recoveries.append(
            WorkoutRecovery(
                workoutStartTime: workout.start,
                heartRate: [60, 120, 180].map { Int(workoutHeartRate(day, workout, at: workout.end + $0).rounded()) }))
    }

    private mutating func addTotals(of day: DemoDay) {
        // Today's maximum so far carries the time of the sync.
        let time = min(day.nextMidnight, lastSync) - 60
        let highest = activity.reversed().prefix { $0.time >= day.midnight }.compactMap(\.heartRate).max()
        guard let highest, isRecorded(time) else { return }
        dailyMaxHeartRate.append(DailyHeartRate(time: time, utcOffset: utcOffset(time), heartRate: highest + 2))
    }

    /// The strap writes one value per second; half an hour is enough to look at.
    private mutating func addSeconds(resting: Double) {
        secondHeartRate = (max(firstWorn, lastSync - 1800)..<lastSync).map { time in
            let value = DemoHeartRate.rest(at: time - lastSync + 1800, resting: resting + 12, seed: seed)
            return SecondHeartRate(time: time, heartRate: Int(value.rounded()))
        }
    }

    // MARK: - What was not measured

    private func hasHRV(_ day: DemoDay) -> Bool {
        !(scenario == .missingData && day.back == 0) && !(scenario.hasLongHistory && day.back == 23)
    }

    private func hasTemperature(_ day: DemoDay) -> Bool { !(scenario == .missingData && day.back == 0) }

    /// Without them the app's own sleep score and VO2max can be seen.
    private func hasStrapScores(_ day: DemoDay) -> Bool { !(scenario == .missingData && day.back == 0) }

    /// Switched off in the strap's settings for the last days.
    private func hasOxygen(_ day: DemoDay) -> Bool { !(scenario == .missingData && day.back <= 9) }

    // MARK: - Values

    private func workoutHeartRate(_ day: DemoDay, _ workout: DemoDay.Workout, at time: Int) -> Double {
        DemoHeartRate.workout(
            at: time - workout.start, duration: workout.seconds, resting: day.restingHeartRate + 16,
            target: workout.targetHeartRate, seed: seed &+ UInt64(day.back))
    }

    private func minute(
        _ time: Int, _ kind: ActivityMinute.Kind, heartRate: Double?, steps: Int?
    ) -> ActivityMinute {
        ActivityMinute(
            time: time, rawMode: kind.rawValue, intensity: nil, steps: steps,
            heartRate: heartRate.map { Int($0.rounded()) }, rawSleep: [])
    }

    private func percent(_ value: Double) -> Int { min(100, Int(value.rounded())) }
    private func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }
}
