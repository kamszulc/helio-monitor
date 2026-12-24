import Foundation
import HelioProtocol

/// What happens on one made-up day, before it is turned into measurements.
///
/// Days are counted back from today (`back` 0), so a scenario looks the same on whatever date it is opened.
struct DemoDay {
    struct Workout {
        let sport: Int
        let start: Int
        let seconds: Int
        let targetHeartRate: Double
        /// 223 is what the strap noticed by itself; it then waits before it ends the record.
        var idleSeconds: Int { sport == WorkoutSport.detectedActivity ? 600 : 0 }

        var end: Int { start + seconds }
    }

    let back: Int
    let day: CalendarDay
    /// UTC epoch seconds, like every time here.
    let midnight: Int
    let nextMidnight: Int

    // The night that ended on this day.
    let stages: [SleepStage]
    let sleepScore: Int
    let restingHeartRate: Double
    /// Where in the night the heart rate is lowest, 0-1.
    let lowestPoint: Double
    let hrv: Double
    let skinTemperature: Double
    let breathing: Double
    let oxygen: Double

    // The day itself.
    let walks: [Range<Int>]
    let nap: Range<Int>?
    let charging: Range<Int>?
    /// In order of time, not overlapping.
    let workouts: [Workout]
    /// How many days ago. Before `DemoData.firstRunDays`, and nothing else names it.
    static let hourTraining = 87
    let tension: Double

    var sleepStart: Int { stages.first?.start ?? midnight }
    var sleepEnd: Int { stages.last?.end ?? midnight }
    var sleep: Range<Int> { sleepStart..<sleepEnd }

    init(back: Int, today: CalendarDay, calendar: Calendar, scenario: DemoScenario, seed: UInt64) {
        self.back = back
        func midnight(_ back: Int) -> Int {
            let parts = DateComponents(year: today.year, month: today.month, day: today.day - back)
            return Int((calendar.date(from: parts) ?? .distantPast).timeIntervalSince1970)
        }
        let start = midnight(back)
        self.midnight = start
        nextMidnight = midnight(back - 1)
        day = CalendarDay(epochSeconds: start + 12 * 3600, timeZone: calendar.timeZone)

        // MARK: Night
        var night = DemoRandom(seed: seed, stream: .night, index: back)
        let isWeak = scenario == .weakNight && back == 0
        let isGood = scenario == .goodNight && back == 0
        let isIll = DemoHistory.illDays.contains(back)
        // Slow change over the months, so 90-day trends have a shape.
        let age = Double(back) / Double(DemoHistory.longHistoryDays)
        let progress = age < 1 ? age : 1 + 0.4 * sin(age - 1)
        let wave = sin(Double(back) / 11)

        // Good and bad nights: everything moves together, as it does in life.
        let quality = night.noise(1)

        var resting = 51.5 + 3 * progress - 0.6 * wave - 1.3 * quality + night.noise(0.6)
        var hrv = (52 - 5 * progress + 2 * wave) * exp(0.1 * quality + night.noise(0.05))
        var temperature = 34.1 + night.noise(0.11)
        var breathing = 14.2 + night.noise(0.25)
        var asleep = 465 + Int(26 * quality + night.noise(14))
        var awake = night.whole(10...32)
        // Minutes after 22:00.
        var bedtime = 70 + Int(night.noise(22))
        if isGood { (resting, hrv, asleep, awake, bedtime) = (49, 63, 502, 14, 40) }
        if isWeak { (resting, hrv, asleep, awake, bedtime) = (59.5, 34, 318, 41, 205) }
        if isIll { (resting, hrv) = (resting + 7, hrv * 0.68) }
        if isWeak || isIll { (temperature, breathing) = (34.85, 16) }
        restingHeartRate = resting
        self.hrv = hrv
        skinTemperature = temperature
        self.breathing = breathing
        oxygen = 96.6 + night.noise(0.4)
        lowestPoint = isWeak ? 0.88 : 0.55 + night.noise(0.06)
        stages = Self.stages(
            from: start - 2 * 3600 + bedtime * 60, asleep: asleep, awake: awake,
            random: DemoRandom(seed: seed, stream: .stages, index: back))
        let score = 82 + 0.18 * Double(asleep - 465) - 0.35 * Double(awake - 20) + night.noise(2.5)
        sleepScore = min(98, max(20, Int(score)))

        // MARK: Day
        var random = DemoRandom(seed: seed, stream: .day, index: back)
        func range(_ minuteOfDay: Int, minutes: Int) -> Range<Int> {
            start + minuteOfDay * 60..<start + (minuteOfDay + minutes) * 60
        }
        walks = [8 * 60 + 10, 12 * 60 + 20, 16 * 60 + 15, 20 * 60].map { minute in
            range(minute + random.whole(-8...8), minutes: random.whole(9...24))
        }
        nap = back % 15 == 2 ? range(14 * 60 + random.whole(0...40), minutes: random.whole(20...35)) : nil
        charging = back % 6 == 4 ? range(21 * 60 + random.whole(0...20), minutes: 35) : nil
        tension = isWeak ? 14 : random.noise(5)

        let isSkipped = random.unit() < 0.15 && back != 1 || isIll
        let sport: (id: Int, minutes: Int, heartRate: Double)? =
            switch back % 7 {
            case 1: scenario == .weakNight && back == 1 ? (1, 78, 164) : (1, 42, 151)
            case 3: (52, 50, 122)
            case 6: (4, 65, 138)
            default: nil
            }
        let workout: Workout? = sport.flatMap { sport in
            guard !isSkipped, back > 0 else { return nil }
            // One training was at another time: a kind from the hour.
            let earliest = back == Self.hourTraining ? 14 * 60 : 16 * 60 + 50
            return Workout(
                sport: sport.id, start: start + (earliest + random.whole(0...40)) * 60,
                seconds: (sport.minutes + random.whole(-4...4)) * 60, targetHeartRate: sport.heartRate)
        }
        workouts =
            if let workout, back % 14 == 3 {
                // Every third one is an easy one at home.
                Self.halves(of: workout, extraHeartRate: back / 14 % 3 == 2 ? 0 : 30)
            } else if back % 7 == 2 {
                // Up the stairs with the shopping: the strap takes it for a workout.
                [
                    Workout(
                        sport: WorkoutSport.detectedActivity, start: start + 18 * 3600, seconds: 300,
                        targetHeartRate: 128)
                ]
            } else {
                [workout].compactMap(\.self)
            }
    }

    /// The same training noticed by the strap itself, as two records with a break between them.
    /// - Parameter extraHeartRate: More than 0 for a harder one, which is also longer.
    private static func halves(of workout: Workout, extraHeartRate: Double) -> [Workout] {
        let workout = Workout(
            sport: workout.sport, start: workout.start, seconds: workout.seconds * (extraHeartRate > 0 ? 8 : 5) / 5,
            targetHeartRate: workout.targetHeartRate + extraHeartRate)
        let first = Workout(
            sport: WorkoutSport.detectedActivity, start: workout.start, seconds: workout.seconds / 2,
            targetHeartRate: workout.targetHeartRate)
        return [
            first,
            Workout(
                sport: first.sport, start: first.end + 14 * 60, seconds: first.seconds,
                targetHeartRate: workout.targetHeartRate + 6),
        ]
    }

    /// Cycles of about 90 minutes: deep sleep mostly early, REM mostly late.
    private static func stages(from start: Int, asleep: Int, awake: Int, random: DemoRandom) -> [SleepStage] {
        var random = random
        let cycles = max(1, Int((Double(asleep) / 92).rounded()))
        var stages: [SleepStage] = []
        var time = start
        func add(_ kind: SleepStage.Kind, minutes: Int) {
            guard minutes > 0 else { return }
            stages.append(SleepStage(kind: kind, start: time, end: time + minutes * 60))
            time += minutes * 60
        }
        for cycle in 0..<cycles {
            let length = asleep * (cycle + 1) / cycles - asleep * cycle / cycles
            let depth = Double(cycle) / Double(max(1, cycles - 1))
            let deep = Int(Double(length) * max(0.03, 0.34 - 0.36 * depth)) + random.whole(-2...2)
            let rem = Int(Double(length) * (0.09 + 0.24 * depth)) + random.whole(-3...3)
            let light = length - max(0, deep) - max(0, rem)
            let first = light * random.whole(35...65) / 100
            add(.light, minutes: first)
            add(.deep, minutes: deep)
            add(.light, minutes: light - first)
            add(.rem, minutes: rem)
            if cycle < cycles - 1 {
                add(.awake, minutes: awake * (cycle + 1) / (cycles - 1) - awake * cycle / (cycles - 1))
            }
        }
        return stages
    }

    func nightHeartRate(at time: Int) -> Double {
        let position = Double(time - sleepStart) / Double(max(1, sleepEnd - sleepStart))
        return restingHeartRate + 14 * pow(abs(position - lowestPoint), 1.4)
    }
}
