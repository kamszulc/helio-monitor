import Foundation
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// Made-up data for looking at the app without a strap. The same scenario, seed, time and zone always give the
/// same data. Nothing here comes from a real person.
public struct DemoData: Sendable {
    public static let defaultSeed: UInt64 = 18

    /// What the live heart rate shows.
    public enum Activity: Sendable {
        case rest
        /// 20 minutes through all zones, then settling down. The pulse is lost for a few seconds on the way.
        case workout
    }

    public let scenario: DemoScenario
    public let seed: UInt64
    /// The moment the scenario takes place. Screens show times and ages against this, not the phone's clock.
    public let now: Date
    public let timeZone: TimeZone

    public init(
        _ scenario: DemoScenario, seed: UInt64 = defaultSeed, now: Date, timeZone: TimeZone = .current
    ) {
        self.scenario = scenario
        self.seed = seed
        self.now = now
        self.timeZone = timeZone
    }

    /// 9:41 on the day of `date`: every scenario is over breakfast, whatever the real time.
    public static func morning(of date: Date = .now, timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(bySettingHour: 9, minute: 41, second: 0, of: date) ?? date
    }

    public var profile: UserProfile {
        UserProfile(birthYear: birthYear, sex: .male, heightCentimetres: 180, weightKilograms: 78)
    }

    /// In the middle of the sea.
    static let club = Coordinate(latitude: 10, longitude: -40)
    static let home = Coordinate(latitude: 10.1, longitude: -40)
    /// The last one waits for the internet, which sample data never uses.
    static var places: [WorkoutPlace] {
        [
            WorkoutPlace(
                name: localized(.DemoData.placeClub), kind: .bjj, address: localized(.DemoData.addressClub),
                coordinate: club),
            WorkoutPlace(
                name: localized(.DemoData.placeHome), kind: .home, address: localized(.DemoData.addressHome),
                coordinate: home),
            WorkoutPlace(name: localized(.DemoData.placeGym), kind: .gym, address: localized(.DemoData.addressGym)),
        ]
    }

    /// The first fits only `DemoDay.hourTraining`, the second only `DemoZeppExport`.
    static var hourRules: [HourRule] {
        [
            HourRule(start: 13 * 60 + 30, end: 15 * 60 + 15, kind: .gym, name: localized(.DemoData.ruleHall)),
            HourRule(start: 16 * 60, end: 16 * 60 + 45, kind: .bjj),
        ]
    }
    static var partnerName: String { localized(.DemoData.partner) }

    /// How long ago the sample user got the version that names older trainings by the hour. Newer ones without a
    /// place stay without a kind.
    static let firstRunDays = 60.0

    public var battery: BatteryInfo { BatteryInfo(level: 72, isCharging: false) }
    public var firmware: String { "3.25.0.3" }
    /// False: connecting fails, live streams end with `StrapError.notConnected`.
    public var isStrapNearby: Bool { scenario != .staleSync }

    /// A new database in memory, filled the way a sync would do it. There is deliberately no way to fill an
    /// existing one: sample data can never get into the real database.
    /// - Parameter isSynced: False leaves out the time of the last complete sync, as if the first one was still running.
    public func makeDatabase(isSynced: Bool = true) async throws -> HelioDatabase {
        let database = try HelioDatabase(now: now.addingTimeInterval(-86_400 * Self.firstRunDays))
        try await database.save(profile)
        try await history.store(in: database, timeZone: timeZone, isSynced: isSynced)
        if isSynced {
            for place in Self.places { try await database.save(place) }
            for stay in history.stays { try await database.save(stay) }
            for rule in Self.hourRules { try await database.save(rule) }
            try await database.setPartnerName(Self.partnerName)
        }
        try await database.updateDailyResults(now: now, timeZone: timeZone)
        try await database.updateKinds(now: now)
        return database
    }

    /// One sample per second, like `StrapSession.liveHeartRate()`, dated from `now` on.
    /// - Parameter interval: Real time between samples; shorten it in tests.
    public func liveHeartRate(
        _ activity: Activity = .rest, every interval: Duration = .seconds(1)
    ) -> AsyncThrowingStream<HeartRateSample, any Error> {
        AsyncThrowingStream { output in
            guard isStrapNearby else { return output.finish(throwing: StrapError.notConnected) }
            let task = Task {
                var second = 0
                while !Task.isCancelled {
                    output.yield(
                        HeartRateSample(
                            date: now.addingTimeInterval(TimeInterval(second)), bpm: liveBPM(activity, at: second)))
                    second += 1
                    try? await Task.sleep(for: interval)
                }
                output.finish()
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    func liveBPM(_ activity: Activity, at second: Int) -> Int? {
        let resting = scenario == .weakNight ? 72.0 : 61.0
        switch activity {
        case .rest:
            return Int(DemoHeartRate.rest(at: second, resting: resting, seed: seed).rounded())
        case .workout:
            guard !(200..<208).contains(second) else { return nil }
            let duration = 20 * 60
            // From easy to all-out over the 20 minutes.
            let target = 118 + 48 * min(1, Double(second) / Double(duration))
            let value = DemoHeartRate.workout(
                at: second, duration: duration, resting: resting, target: target, seed: seed)
            return Int(value.rounded())
        }
    }

    var history: DemoHistory {
        DemoHistory(
            scenario: scenario, seed: seed, now: now, timeZone: timeZone, maximumHeartRate: 208 - Self.age * 7 / 10)
    }

    private static let age = 36
    private var birthYear: Int {
        CalendarDay(epochSeconds: Int(now.timeIntervalSince1970), timeZone: timeZone).year - Self.age
    }
}

extension DemoHistory {
    /// What the strap keeps in its history and the app reads.
    static let types: [HistoryType] = [
        .activity, .sleep, .secondHeartRate, .hrvRMSSD, .hrvSDNN, .restingHeartRate, .dailyMaxHeartRate, .spo2Single,
        .spo2Sleep, .stressAllDay, .skinTemperature, .sleepBreathRate, .workoutSummary, .workoutEffect,
        .recoveryHeartRate,
    ]

    func store(in database: HelioDatabase, timeZone: TimeZone, isSynced: Bool = true) async throws {
        func save(_ type: HistoryType, _ records: HealthRecords) async throws {
            let start = HistoryTime(epochSeconds: lastSync, timeZone: timeZone)
            try await database.save(
                ParsedHistory(records: records, nextCursor: lastSync, skippedRecords: 0, droppedBytes: 0),
                from: HistoryChunk(type: type, firstRecordTime: start, payload: []), timeZone: timeZone)
        }
        try await save(.activity, .activity(activity))
        try await save(.sleep, .sleep(sleep))
        try await save(.secondHeartRate, .heartRate(secondHeartRate))
        try await save(.hrvRMSSD, .hrvRMSSD(hrvRMSSD))
        try await save(.hrvSDNN, .hrvSDNN(hrvSDNN))
        try await save(.restingHeartRate, .restingHeartRate(restingHeartRate))
        try await save(.dailyMaxHeartRate, .dailyMaxHeartRate(dailyMaxHeartRate))
        try await save(.spo2Single, .spo2(spo2))
        try await save(.spo2Sleep, .sleepSpO2(sleepSpO2))
        try await save(.stressAllDay, .stress(stress))
        try await save(.skinTemperature, .skinTemperature(skinTemperature))
        try await save(.sleepBreathRate, .breathRate(breathRate))
        for workout in workouts { try await database.save(.success(workout), nextCursor: lastSync) }
        for starts in namedBJJ { try await database.setKind(.bjj, source: .manual, of: .strap(starts)) }
        for (company, trainings) in companies {
            for starts in trainings { try await database.setCompany(company, of: .strap(starts)) }
        }
        for effect in effects { try await database.save(effect, nextCursor: lastSync, timeZone: timeZone) }
        try await database.save(recoveries, nextCursor: lastSync, timeZone: timeZone)
        let date = Date(timeIntervalSince1970: TimeInterval(lastSync))
        for type in Self.types + (isSynced ? [.wholeSync] : []) { try await database.markSynced(type, at: date) }
    }
}
