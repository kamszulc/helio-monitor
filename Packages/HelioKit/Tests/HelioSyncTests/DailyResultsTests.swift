import Foundation
import GRDB
import Testing

@testable import HelioAnalytics
@testable import HelioProtocol
@testable import HelioStore
@testable import HelioSync

/// Days of plain records: asleep from 23:00 to 07:00, a walk at noon.
@Suite(.timeLimit(.minutes(1))) struct DailyResultsTests {
    private static let firstDay = CalendarDay(year: 2026, month: 11, day: 2)
    private static let count = 20
    private static let lastDay = CalendarDay(number: firstDay.number + count - 1)
    private static let allDays = firstDay...lastDay
    /// Noon of the last day.
    private static let now = Date(timeIntervalSince1970: TimeInterval(midnight(count - 1) + 12 * 3600))

    /// Of the day `index` days after the first, in Warsaw in winter.
    private static func midnight(_ index: Int) -> Int { (firstDay.number + index) * 86_400 - 3600 }

    private func save(
        _ records: HealthRecords, _ type: HistoryType, to database: HelioDatabase, timeZone: TimeZone = warsaw
    ) async throws {
        let chunk = HistoryChunk(
            type: type, firstRecordTime: HistoryTime(epochSeconds: Self.midnight(0), timeZone: timeZone), payload: [])
        try await database.save(
            ParsedHistory(records: records, nextCursor: nil, skippedRecords: 0, droppedBytes: 0), from: chunk,
            timeZone: timeZone)
    }

    private func sleep(_ index: Int, naps: [SleepRecord.Nap] = []) -> SleepRecord {
        let midnight = Self.midnight(index)
        let main = SleepRecord.MainSleep(
            start: midnight - 3600, end: midnight + 7 * 3600, onBed: nil, offBed: nil,
            stages: [
                SleepStage(kind: .light, start: midnight - 3600, end: midnight + 4 * 3600),
                SleepStage(kind: .awake, start: midnight + 4 * 3600, end: midnight + 4 * 3600 + 600),
                SleepStage(kind: .deep, start: midnight + 4 * 3600 + 600, end: midnight + 7 * 3600),
            ],
            averageHeartRate: nil, score: 80 + index % 3, remMinutes: nil, lightMinutes: 300, deepMinutes: 170,
            awakeMinutes: 10)
        return SleepRecord(
            time: midnight + 8 * 3600, day: CalendarDay(number: Self.firstDay.number + index), belongTime: midnight,
            version: 2, mainSleep: main, naps: naps)
    }

    private func fill(_ database: HelioDatabase, _ days: Range<Int>) async throws {
        for index in days {
            let midnight = Self.midnight(index)
            let minutes = (0..<1440).map { minute in
                let isAsleep = minute < 420 || minute >= 1380
                let isWalk = (720..<760).contains(minute)
                return ActivityMinute(
                    time: midnight + minute * 60, rawMode: 0, intensity: nil, steps: isWalk ? 100 : nil,
                    heartRate: isAsleep ? 50 + index % 3 : isWalk ? 120 : 65, rawSleep: [])
            }
            try await save(.activity(minutes), .activity, to: database)
            try await save(.sleep([sleep(index)]), .sleep, to: database)
            let samples = (0..<40).map {
                HRVSample(time: midnight + $0 * 600, utcOffset: 3600, milliseconds: Double(40 + index % 4))
            }
            try await save(.hrvRMSSD(samples), .hrvRMSSD, to: database)
            try await save(
                .skinTemperature(
                    (0..<60).map {
                        SkinTemperatureMinute(time: midnight + $0 * 60, skinCelsius: 34.5, ambientCelsius: nil)
                    }), .skinTemperature, to: database)
            try await save(
                .restingHeartRate([DailyHeartRate(time: midnight + 7 * 3600, utcOffset: 3600, heartRate: 54)]),
                .restingHeartRate, to: database)
        }
    }

    private func update(_ database: HelioDatabase, now: Date = now) async throws {
        try await database.updateDailyResults(now: now, timeZone: warsaw)
    }

    private func filled() async throws -> HelioDatabase {
        let database = try HelioDatabase()
        try await database.save(UserProfile(birthYear: 1986))
        try await fill(database, 0..<Self.count)
        try await update(database)
        return database
    }

    @Test func everyDayHasResults() async throws {
        let database = try await filled()
        let nights = try await database.nights(in: Self.allDays)
        let loads = try await database.dailyLoads(in: Self.allDays)
        let recoveries = try await database.recoveries(in: Self.allDays)
        #expect(nights.count == Self.count)
        #expect(loads.count == Self.count)
        #expect(recoveries.count == Self.count)

        let night = try #require(nights[Self.lastDay])
        #expect(night.isValid)
        #expect(night.minutesAsleep == 470)
        #expect(night.minutesAwakeAfterOnset == 10)
        #expect(night.strapSleepScore == 81)
        #expect(night.rmssd == 43)
        // The hour before midnight has the heart rate of the day before.
        #expect(night.restingHeartRate == 50)
        #expect(night.skinTemperature == 34.5)
        // Not measured.
        #expect(night.breathingRate == nil)
        #expect(night.bloodOxygen == nil)

        let load = try #require(loads[Self.lastDay])
        #expect(load.everyday > 0)
        #expect(load.workouts == 0)
        #expect(load.heartRateMinutes == 1440)

        // The first score comes after seven valid nights.
        #expect(recoveries[Self.firstDay]?.withheld == .tooFewNights(have: 0, need: 7))
        let last = try #require(recoveries[Self.lastDay])
        #expect(last.phase == .full)
        #expect(last.score != nil)
        #expect(last.contributor(.previousLoad)?.score != nil)
        #expect(last.contributor(.sleepBalance)?.usual == nil)
        let history = RecoveryHistory(nights: Array(nights.values), loads: Array(loads.values), sleepNeed: 480)
        #expect(last.score == history.recovery(on: DayNumber(Self.lastDay)).score)
    }

    /// In parts, with an update after each, or all at once: the same results.
    @Test func updatingBitByBitGivesTheSameAsAllAtOnce() async throws {
        let whole = try await filled()
        let database = try HelioDatabase()
        try await database.save(UserProfile(birthYear: 1986))
        for days in [0..<9, 9..<10, 10..<17, 17..<Self.count] {
            try await fill(database, days)
            try await update(
                database, now: Date(timeIntervalSince1970: TimeInterval(Self.midnight(days.upperBound - 1) + 7200)))
        }
        try await update(database)
        #expect(try await database.contents()["daily_result"] == whole.contents()["daily_result"])
    }

    @Test func aLaterNightCorrectsTheEveningBefore() async throws {
        let database = try await filled()
        func load() async throws -> Double? {
            try await database.dailyLoads(in: Self.allDays)[Self.lastDay]?.everyday
        }
        let usual = try #require(try await load())
        // A racing heart for the last half an hour of the day counts as effort until it turns out to be sleep.
        let minutes = (1410..<1440).map { minute in
            ActivityMinute(
                time: Self.midnight(Self.count - 1) + minute * 60, rawMode: 0, intensity: nil, steps: nil,
                heartRate: 130, rawSleep: [])
        }
        try await save(.activity(minutes), .activity, to: database)
        try await update(database)
        #expect(try #require(try await load()) > usual + 10)
        try await save(.sleep([sleep(Self.count)]), .sleep, to: database)
        try await update(database, now: Self.now.addingTimeInterval(86_400))
        #expect(try await load() == usual)
        let next = CalendarDay(number: Self.lastDay.number + 1)
        // No activity yet: the night exists, but is not valid, and there is no load.
        #expect(try await database.nights(in: next...next)[next]?.shortfalls == [.rmssd, .heartRate])
        #expect(try await database.dailyLoads(in: next...next).isEmpty)
        #expect(
            try await database.recoveries(in: next...next)[next]?.withheld == .nightNotValid([.rmssd, .heartRate]))
    }

    @Test func theProfileChangesResults() async throws {
        let database = try await filled()
        let before = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay])
        #expect(try await database.recoveries(in: Self.allDays)[Self.lastDay]?.contributor(.sleep)?.usual == 480)
        try await database.save(UserProfile(maximumHeartRate: 160, sleepNeedMinutes: 540))
        #expect(try await database.recoveries(in: Self.allDays).isEmpty)
        try await update(database)
        let after = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay])
        #expect(after.total > before.total)
        #expect(try await database.recoveries(in: Self.allDays)[Self.lastDay]?.contributor(.sleep)?.usual == 540)

        // Without any maximum heart rate there is no load, not a load of 0; recovery does without it.
        try await database.save(UserProfile())
        try await update(database)
        #expect(try await database.dailyLoads(in: Self.allDays).isEmpty)
        let last = try #require(try await database.recoveries(in: Self.allDays)[Self.lastDay])
        #expect(last.score != nil)
        #expect(last.contributor(.previousLoad)?.missing == .notMeasured)
    }

    @Test func nothingToDoLeavesTheResultsAlone() async throws {
        let database = try await filled()
        try await database.writer.write { db in try db.execute(sql: "UPDATE daily_result SET value = value || ' '") }
        let before = try await database.contents()
        try await update(database)
        #expect(try await database.contents() == before)

        let empty = try HelioDatabase()
        try await update(empty)
        #expect(try await empty.contents().isEmpty)
    }

    @Test func napsPayOffSleepDebtFromTheNextMorning() async throws {
        let database = try await filled()
        func debt() async throws -> Double? {
            try await database.recoveries(in: Self.allDays)[Self.lastDay]?.contributor(.sleepBalance)?.value
        }
        let before = try #require(try await debt())
        let start = Self.midnight(Self.count - 2) + 15 * 3600
        let nap = SleepRecord.Nap(
            stages: [
                SleepStage(kind: .light, start: start, end: start + 1200),
                SleepStage(kind: .awake, start: start + 1200, end: start + 1800),
            ], start: start, end: start + 1800)
        #expect(sleep(0, naps: [nap]).napMinutes == 20)
        #expect(sleep(0).napMinutes == nil)
        try await save(.sleep([sleep(Self.count - 2, naps: [nap])]), .sleep, to: database)
        try await update(database)
        #expect(try #require(try await debt()) < before)
    }

    @Test func aWorkoutCountsWithItsOwnHeartRate() async throws {
        let database = try await filled()
        let before = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay])
        let start = Self.midnight(Self.count - 1) + 9 * 3600
        let summary = WorkoutSummary(
            startTime: start, utcOffset: 3600, sportType: 1, sportSubtype: nil, totalSeconds: 1800,
            exerciseSeconds: nil, calories: nil, averageHeartRate: nil, maximumHeartRate: nil, minimumHeartRate: nil,
            aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil, trainingLoad: nil, vo2Max: nil, steps: nil)
        let detail = WorkoutDetail(
            heartRate: (0..<1980).map { .init(time: (start + $0) * 1000, bpm: 150) }, events: [])
        try await database.save(
            .success(StrapWorkout(summary: summary, detail: detail, detailRetryCursor: nil)), nextCursor: start + 1)
        try await update(database)
        let after = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay])
        #expect(after.workouts > 30)
        #expect(after.missingWorkoutMinutes == 0)
        #expect(after.everyday == before.everyday)
    }

    /// The day follows the clock of the place where it was recorded, whatever zone the phone is in now.
    @Test func daysKeepTheirOwnLength() async throws {
        let database = try HelioDatabase()
        let sunday = CalendarDay(year: 2026, month: 10, day: 25)
        let start = sunday.number * 86_400 - 2 * 3600
        let minutes = (-60..<25 * 60 + 60).map { minute in
            ActivityMinute(
                time: start + minute * 60, rawMode: 0, intensity: nil, steps: nil, heartRate: 60, rawSleep: [])
        }
        try await save(.activity(minutes), .activity, to: database)
        let (range, none) = try await database.updateResults { update in
            (try update.timeRange(of: sunday), try update.timeRange(of: Self.lastDay))
        }
        #expect(range == start..<start + 25 * 3600)
        #expect(none == nil)
    }

    @Test func resultsSurviveJSON() async throws {
        let database = try await filled()
        let stored = try await database.recoveries(in: Self.allDays)
        for recovery in stored.values {
            let copy = try JSONDecoder().decode(Recovery.self, from: JSONEncoder().encode(recovery))
            #expect(copy == recovery)
        }
        #expect(Set(stored.values.map(\.phase)) == [.collecting, .learning, .full])
    }

    /// The five results of the Today screen, on a day like any other, in the first week and without the strap.
    @Test func scoresOfTheDay() async throws {
        let database = try await filled()
        // Workouts to tell easy from hard with, and the strap's own fitness after one of them.
        for index in [8, 12, 18] {
            let start = Self.midnight(index) + 9 * 3600
            let summary = WorkoutSummary(
                startTime: start, utcOffset: 3600, sportType: 1, sportSubtype: nil, totalSeconds: 3600,
                exerciseSeconds: nil, calories: nil, averageHeartRate: nil, maximumHeartRate: nil,
                minimumHeartRate: nil, aerobicTrainingEffect: 3, anaerobicTrainingEffect: nil, trainingLoad: nil,
                vo2Max: index == 12 ? 48 : nil, steps: nil)
            let detail = WorkoutDetail(
                heartRate: (0..<3780).map { .init(time: (start + $0) * 1000, bpm: 150) }, events: [])
            try await database.save(
                .success(StrapWorkout(summary: summary, detail: detail, detailRetryCursor: nil)), nextCursor: start)
        }
        // The strap was off for the whole day after the last one.
        let next = Self.now.addingTimeInterval(86_400)
        try await update(database, now: next)
        let empty = CalendarDay(number: Self.lastDay.number + 1)
        let days = Self.firstDay...empty

        let sleep = try await database.sleepScores(in: days)
        #expect(sleep.count == Self.count + 1)
        #expect(sleep[Self.lastDay]?.value == 81 && sleep[Self.lastDay]?.source == .strap)
        #expect(sleep[empty]?.withheld == .noNight)

        let readiness = try await database.trainingReadiness(in: days)
        #expect(readiness[Self.firstDay]?.withheld == .noRecovery(.tooFewNights(have: 0, need: 7)))
        let last = try #require(readiness[Self.lastDay])
        #expect(last.score != nil && last.lastHardTraining != nil)
        #expect(last.time == Self.midnight(Self.count) - 60)
        #expect(readiness[empty]?.withheld == .noRecovery(.noNight))

        let energies = try await database.energies(in: days)
        #expect(energies.count == Self.count + 1)
        #expect(energies.values.filter { $0.withheld == nil }.count == Self.count)
        #expect(try #require(energies[Self.lastDay]?.atWake) > 80)
        #expect(energies[empty]?.withheld == .notWorn)

        let focus = try await database.loadFocuses(in: days)
        #expect(focus[Self.firstDay]?.withheld == .tooFewDays(have: 1, need: 7))
        #expect(focus[Self.lastDay]?.trainingDays == 3 && focus[Self.lastDay]?.withheld == nil)

        let fitness = try await database.vo2Max(in: days)
        #expect(fitness[Self.firstDay]?.value == nil)
        #expect(fitness[Self.lastDay]?.value == 48 && fitness[Self.lastDay]?.source == .strap)
        #expect(fitness[Self.lastDay]?.withheld == .profileIncomplete([.sex, .height, .weight]))
    }

    /// Without an age the profile gives no maximum heart rate, and nothing is easy or hard.
    @Test func withoutAMaximumHeartRateTheReasonSaysSo() async throws {
        let database = try await filled()
        try await database.save(UserProfile())
        try await update(database)
        let days = Self.lastDay...Self.lastDay
        #expect(try await database.energies(in: days)[Self.lastDay]?.withheld == .noMaximumHeartRate)
        #expect(try await database.loadFocuses(in: days)[Self.lastDay]?.withheld == .noMaximumHeartRate)
        #expect(try await database.trainingReadiness(in: days)[Self.lastDay]?.withheld == .noMaximumHeartRate)
        #expect(try await database.sleepScores(in: days)[Self.lastDay]?.value != nil)
    }

    @Test func aSyncWorksOutTheResults() async throws {
        let setup = try await Setup(syntheticHistory())
        try await setup.run()
        let day = CalendarDay(epochSeconds: workoutStart, timeZone: warsaw)
        #expect(try await setup.database.recoveries(in: day...day)[day]?.score == nil)
        #expect(try await setup.database.recoveries(in: day...day).count == 1)
        // The last of the three nights is the one before the workout.
        let night = CalendarDay(number: day.number - 1)
        #expect(try await setup.database.nights(in: night...night)[night]?.strapSleepScore == 84)
    }

    /// The walk at noon, recorded by the phone, by the strap, and by both.
    @Test func aWorkoutRecordedTwiceCountsOnce() async throws {
        let index = Self.count - 1
        let start = Self.midnight(index) + 720 * 60
        func load(phone: Bool, strap: Bool) async throws -> Double {
            let database = try await filled()
            if phone {
                try await database.startPhoneWorkout(
                    PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: 180, endTime: start + 2400))
                #expect(
                    try await database.addHeartRate(
                        (0..<2400).map { .init(time: start + $0, bpm: 150) }, toPhoneWorkoutAt: start))
            }
            if strap {
                let summary = WorkoutSummary(
                    startTime: start + 120, utcOffset: 3600, sportType: 1, sportSubtype: nil, totalSeconds: 2160,
                    exerciseSeconds: nil, calories: nil, averageHeartRate: nil, maximumHeartRate: nil,
                    minimumHeartRate: nil, aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil,
                    trainingLoad: nil, vo2Max: nil, steps: nil)
                let detail = WorkoutDetail(
                    heartRate: (0..<2340).map { .init(time: (start + 120 + $0) * 1000, bpm: 150) }, events: [])
                try await database.save(
                    .success(StrapWorkout(summary: summary, detail: detail, detailRetryCursor: nil)),
                    nextCursor: start)
            }
            try await update(database)
            let loads = try await database.dailyLoads(in: Self.lastDay...Self.lastDay)
            return try #require(loads[Self.lastDay]).workouts
        }
        let phone = try await load(phone: true, strap: false)
        #expect(phone > 0)
        #expect(try await load(phone: false, strap: true) > 0)
        #expect(try await load(phone: true, strap: true) == phone)
        #expect(try await load(phone: false, strap: false) == 0)
    }

    /// The strap calls everything an activity. Only the training counts as a workout, in the load and in the list.
    @Test func everydayMovementIsNotAWorkout() async throws {
        let database = try await filled()
        let midnight = Self.midnight(Self.count - 1)
        func record(at minute: Int, minutes: Int, heartRate: Int, steps: Int? = nil) async throws {
            let start = midnight + minute * 60
            let measured = (0..<minutes).map {
                ActivityMinute(
                    time: start + $0 * 60, rawMode: 0, intensity: nil, steps: steps, heartRate: heartRate, rawSleep: [])
            }
            try await save(.activity(measured), .activity, to: database)
            let summary = WorkoutSummary(
                startTime: start, utcOffset: 3600, sportType: WorkoutSport.detectedActivity, sportSubtype: nil,
                totalSeconds: minutes * 60, exerciseSeconds: nil, calories: nil, averageHeartRate: nil,
                maximumHeartRate: nil, minimumHeartRate: nil, aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil,
                trainingLoad: nil, vo2Max: nil, steps: nil)
            // The strap records on for ten minutes, and three more for the recovery.
            let detail = WorkoutDetail(
                heartRate: (0..<(minutes + 13) * 60).map {
                    .init(time: (start + $0) * 1000, bpm: $0 < minutes * 60 ? heartRate : 65)
                }, events: [])
            try await database.save(
                .success(StrapWorkout(summary: summary, detail: detail, detailRetryCursor: nil)), nextCursor: start)
        }
        try await record(at: 540, minutes: 5, heartRate: 140)
        // The walk of every day at noon.
        try await record(at: 720, minutes: 40, heartRate: 110, steps: 100)
        try await update(database)
        let everyday = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay])
        #expect(everyday.workouts == 0)
        #expect(everyday.everyday > 0)
        #expect(try await database.strapTrainings(in: Self.allDays).trainings.isEmpty)

        try await record(at: 1080, minutes: 30, heartRate: 150)
        try await record(at: 1118, minutes: 30, heartRate: 150)
        try await update(database)
        let load = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay])
        #expect(load.workouts > 60)
        let found = try await database.strapTrainings(in: Self.allDays)
        #expect(found.trainings.map(\.records.count) == [2])
        #expect(found.trainings.first?.training.activeSeconds == 3600)
        #expect(found.hidden.count == 2)
        #expect(try await database.workouts(in: Self.allDays).count == 4)

        // A choice of the user holds the training together, also when the strap sends one more piece of it.
        let training = try #require(found.trainings.first)
        try await database.setKind(.bjj, source: .manual, of: training.reference)
        try await record(at: 1155, minutes: 10, heartRate: 150)
        try await update(database)
        let joined = try #require(try await database.strapTrainings(in: Self.allDays).trainings.first)
        #expect(joined.records.count == 3)
        #expect(joined.kind == WorkoutKindLabel(.bjj, .manual))

        // Half an hour of it, eight minutes of which are a break.
        let part = joined.start + 600..<joined.start + 2400
        try await database.setWindow(part, of: joined.reference)
        try await update(database)
        let cut = try #require(try await database.strapTrainings(in: Self.allDays).trainings.first)
        #expect([cut.training.start, cut.training.end] == [part.lowerBound, part.upperBound])
        #expect(cut.training.activeSeconds == 1320)
        // The made-up tail of the first record reaches into the second one.
        #expect(try #require(cut.averageHeartRate) > 140)
        let partLoad = try #require(try await database.dailyLoads(in: Self.allDays)[Self.lastDay]).workouts
        #expect(partLoad > 0 && partLoad < load.workouts * 0.6)

        // Only the last record is left, and still all of it can be taken back.
        let last = try #require(joined.records.last).summary.startTime
        try await database.setWindow(last..<last + 600, of: cut.reference)
        try await update(database)
        let short = try await database.strapTrainings(in: Self.allDays)
        #expect(short.trainings.map(\.records.count) == [1])
        #expect(short.trainings.first?.cutOut.count == 2)
        #expect(short.trainings.first?.training.recordedStart == joined.training.recordedStart)
        #expect(short.hidden.count == 2)
        try await database.setWindow(nil, of: try #require(short.trainings.first).reference)
        try await update(database)
        let whole = try #require(try await database.strapTrainings(in: Self.allDays).trainings.first)
        #expect(whole.records == joined.records)
        #expect(whole.kind == WorkoutKindLabel(.bjj, .manual))

        try await database.deleteWorkout(strap: whole.records.map(\.summary.startTime))
        // The strap sends it all again.
        for (minute, minutes) in [(1080, 30), (1118, 30), (1155, 10)] {
            try await record(at: minute, minutes: minutes, heartRate: 150)
        }
        try await update(database)
        let left = try await database.strapTrainings(in: Self.allDays)
        #expect(left.trainings.isEmpty)
        #expect(left.hidden.count == 2)
        #expect(try await database.dailyLoads(in: Self.allDays)[Self.lastDay]?.workouts == 0)
    }

    @Test func maximumForAWorkoutIsTheOneOfTheLoad() async throws {
        let database = try await filled()
        #expect(try await database.maximumHeartRate(on: Self.lastDay)?.value == 180)
        #expect(try await HelioDatabase().maximumHeartRate(on: Self.lastDay) == nil)
        try await database.save(UserProfile(birthYear: 1986, maximumHeartRate: 191))
        #expect(try await database.maximumHeartRate(on: Self.lastDay)?.value == 191)
    }
}
