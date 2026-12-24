import Foundation
import HelioLanguage
import HelioTestSupport
import Testing

@testable import HelioProtocol
@testable import HelioStore
@testable import HelioSync

/// 2026-12-09, midnight in UTC.
private let midnight = 1_796_774_400
private let hour = 3600

/// 5:20-6:10 and 13:15-15:00.
private let gym = HourRule(start: 5 * 60 + 20, end: 6 * 60 + 10, kind: .gym, name: "Hala Próbna")
private let bjj = HourRule(start: 13 * 60 + 15, end: 15 * 60, kind: .bjj)

struct HourRulesTests {
    private func kind(_ hours: Int, _ minutes: Int, _ rules: [HourRule], utcOffset: Int = hour) -> WorkoutKind? {
        HourRules(rules).answer(at: midnight + hours * hour + minutes * 60 - utcOffset, utcOffset: utcOffset)?.kind
    }

    @Test(
        arguments: [
            (5, 19, nil), (5, 20, .gym), (6, 9, .gym), (6, 10, nil), (13, 14, nil), (13, 15, .bjj), (14, 59, .bjj),
            (15, 0, nil), (0, 0, nil),
        ] as [(Int, Int, WorkoutKind?)])
    func limits(hours: Int, minutes: Int, expected: WorkoutKind?) {
        // Winter and summer time, and zones on both sides, also a day away from UTC.
        for offset in [hour, 2 * hour, 0, -8 * hour, 13 * hour, 5 * hour + 1800] {
            #expect(kind(hours, minutes, [gym, bjj], utcOffset: offset) == expected)
        }
        #expect(kind(hours, minutes, []) == nil)
        #expect(kind(hours, minutes, [gym]) == (expected == .gym ? .gym : nil))
    }

    @Test func pastMidnight() {
        let night = HourRule(start: 23 * 60, end: 60, kind: .running)
        for (hours, minutes, expected) in [
            (22, 59, nil), (23, 0, .running), (0, 0, .running), (0, 59, .running), (1, 0, nil),
        ] as [(Int, Int, WorkoutKind?)] {
            for offset in [hour, -8 * hour, 5 * hour + 1800] {
                #expect(kind(hours, minutes, [night], utcOffset: offset) == expected)
            }
        }
        // Up to midnight, and no time at all.
        #expect(kind(23, 59, [HourRule(start: 23 * 60, end: 0, kind: .running)]) == .running)
        #expect(kind(0, 0, [HourRule(start: 23 * 60, end: 0, kind: .running)]) == nil)
        #expect(kind(5, 0, [HourRule(start: 300, end: 300, kind: .running)]) == nil)
    }

    @Test func overlapping() {
        let other = HourRule(start: 6 * 60, end: 7 * 60, kind: .home)
        #expect(kind(5, 59, [gym, other]) == .gym)
        #expect(kind(6, 5, [gym, other]) == nil)
        #expect(kind(6, 5, [other, gym]) == nil)
        #expect(kind(6, 10, [gym, other]) == .home)
        // Of one kind they agree, but not on the place.
        func name(_ rules: [HourRule]) -> String? {
            HourRules(rules).answer(at: midnight + 6 * hour, utcOffset: 0)?.name
        }
        let same = HourRule(start: 6 * 60, end: 7 * 60, kind: .gym)
        #expect(name([gym, same]) == "Hala Próbna")
        #expect(name([gym, HourRule(start: 6 * 60, end: 7 * 60, kind: .gym, name: "Inna")]) == "")
        #expect(name([same]) == "")
    }

    @Test func theHourIsTheWeakestSource() {
        #expect(WorkoutKindLabel.best([.init(.gym, .hour), .init(.home, .place)]) == .init(.home, .place))
        #expect(WorkoutKindLabel.best([.init(.gym, .hour), .init(nil, .manual)]) == .init(nil, .manual))
        #expect(WorkoutKindLabel.best([.init(.bjj, .hourBeforeRules), .init(.gym, .hour)]) == .init(.gym, .hour))
    }
}

struct HistoricalKindTests {
    /// 14:00 in winter in Warsaw.
    private let afternoon = midnight + 13 * hour
    private let firstRun = Date(timeIntervalSince1970: Double(midnight + 86_400))
    private let now = Date(timeIntervalSince1970: Double(midnight + 5 * 86_400))
    private let database: HelioDatabase

    init() async throws {
        database = try HelioDatabase(now: firstRun)
        try await database.save(gym)
        try await database.save(bjj)
    }

    private func recordOnPhone(at start: Int) async throws {
        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: start, utcOffset: hour, maximumHeartRate: nil, endTime: start + hour))
    }

    private func recordOnStrap(at start: Int, sport: Int = WorkoutSport.detectedActivity, seconds: Int = hour)
        async throws
    {
        let summary = WorkoutSummary(
            startTime: start, utcOffset: hour, sportType: sport, sportSubtype: nil, totalSeconds: seconds,
            exerciseSeconds: nil, calories: 200, averageHeartRate: 130, maximumHeartRate: 160, minimumHeartRate: 90,
            aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil, trainingLoad: nil, vo2Max: nil, steps: nil)
        try await database.save(
            .success(StrapWorkout(summary: summary, detail: nil, detailRetryCursor: nil)), nextCursor: start + 1)
    }

    private var days: ClosedRange<CalendarDay> {
        CalendarDay(number: midnight / 86_400 - 400)...CalendarDay(number: midnight / 86_400 + 5)
    }
    private func phoneKinds() async throws -> [WorkoutKindLabel?] {
        try await database.phoneWorkouts(in: days).sorted { $0.start < $1.start }.map { .best($0.labels) }
    }
    private func strapKinds() async throws -> [WorkoutKindLabel?] {
        try await database.strapTrainings(in: days).trainings.map(\.kind)
    }

    /// No place and no stay is known. A year-old training comes after the newer ones.
    @Test(.language(.polish)) func historicalTrainingsGetAKind() async throws {
        try await recordOnPhone(at: afternoon)
        try await recordOnStrap(at: afternoon - 8 * hour - 1800)
        try await database.updateKinds(now: now)
        #expect(try await phoneKinds() == [WorkoutKindLabel(.bjj, .hour)])
        #expect(try await strapKinds() == [WorkoutKindLabel(.gym, .hour)])
        #expect(try await database.places().isEmpty)

        try await recordOnStrap(at: afternoon - 365 * 86_400)
        try await database.updateKinds(now: now)
        #expect(try await strapKinds() == [WorkoutKindLabel(.bjj, .hour), WorkoutKindLabel(.gym, .hour)])

        let contents = try await database.contents()
        try await database.updateKinds(now: now)
        #expect(try await database.contents() == contents)

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try await database.exportCSV([.workouts, .phoneWorkouts], to: folder)
        let texts = try files.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        #expect(texts.count == 2)
        #expect(texts[0].contains(";Siłownia;godzina;"))
        #expect(texts[1].contains(";BJJ;godzina;"))
    }

    @Test func newerTrainingsDoNot() async throws {
        try await recordOnPhone(at: afternoon + 86_400)
        try await recordOnStrap(at: afternoon + 2 * 86_400)
        try await database.updateKinds(now: now)
        #expect(try await phoneKinds() == [nil])
        #expect(try await strapKinds() == [nil])
    }

    @Test func everyOtherSourceComesFirst() async throws {
        try await recordOnStrap(at: afternoon, sport: 1)
        try await recordOnStrap(at: afternoon - 86_400)
        try await recordOnStrap(at: afternoon - 2 * 86_400)
        let sea = Coordinate(latitude: 10, longitude: -40)
        try await database.save(WorkoutPlace(name: "Dom", kind: .home, coordinate: sea))
        try await database.save(
            Stay(coordinate: sea, accuracy: 20, arrival: afternoon - 86_400 - 600, departure: afternoon - 86_400 + hour)
        )
        try await database.updateKinds(now: now)
        #expect(
            try await strapKinds() == [
                WorkoutKindLabel(.bjj, .hour), WorkoutKindLabel(.home, .place), WorkoutKindLabel(.running, .sport),
            ])

        // The user's choice stays, also that there is none.
        try await database.setKind(nil, source: .manual, of: .strap([afternoon - 2 * 86_400]))
        try await database.updateKinds(now: now)
        #expect(try await strapKinds().first == WorkoutKindLabel(nil, .manual))
    }

    @Test func deletedAndHiddenOnesAreLeftAlone() async throws {
        try await recordOnStrap(at: afternoon)
        try await recordOnStrap(at: afternoon - 86_400, seconds: 600)
        try await database.deleteWorkout(strap: [afternoon])
        try await database.updateKinds(now: now)
        #expect(try await database.contents()["workout_kind"] == nil)
    }

    /// The strap noticed it only at 13:20, but it began at 13:10.
    @Test func theStrapFollowsThePhone() async throws {
        try await recordOnPhone(at: afternoon - 3000)
        try await recordOnStrap(at: afternoon - 2400, seconds: 2400)
        try await database.updateKinds(now: now)
        #expect(try await phoneKinds() == [nil])
        #expect(try await strapKinds() == [nil])

        // The user cuts off the warm-up, and brings it back.
        try await database.setWindow(afternoon - 1800..<afternoon, of: .phone(afternoon - 3000))
        try await database.updateKinds(now: now)
        #expect(try await phoneKinds() == [WorkoutKindLabel(.bjj, .hour)])
        try await database.setWindow(nil, of: .phone(afternoon - 3000))
        try await database.updateKinds(now: now)
        #expect(try await phoneKinds() == [nil])
    }

    /// Changed hours name everything anew, but not what older versions of the app and the user said.
    @Test func changedHours() async throws {
        try await recordOnStrap(at: afternoon - 86_400)
        try await recordOnStrap(at: afternoon)
        try await database.setKind(.home, source: .hourBeforeRules, of: .strap([afternoon]))
        try await database.updateKinds(now: now)
        #expect(try await strapKinds() == [WorkoutKindLabel(.bjj, .hour), WorkoutKindLabel(.bjj, .hour)])
        #expect(try await database.hourRuleName(ofTrainingAt: afternoon, utcOffset: hour) == nil)

        var changed = bjj
        (changed.kind, changed.name) = (.cycling, "Tor")
        try await database.save(changed)
        try await database.updateKinds(now: now)
        #expect(try await strapKinds() == [WorkoutKindLabel(.cycling, .hour), WorkoutKindLabel(.cycling, .hour)])
        #expect(try await database.hourRuleName(ofTrainingAt: afternoon, utcOffset: hour) == "Tor")

        try await database.setKind(.running, source: .manual, of: .strap([afternoon - 86_400]))
        try await database.deleteHourRule(bjj.id)
        try await database.updateKinds(now: now)
        #expect(
            try await strapKinds() == [WorkoutKindLabel(.running, .manual), WorkoutKindLabel(.home, .hourBeforeRules)])
    }

    /// Neither a later launch nor erasing everything moves the limit.
    @Test func theFirstRunIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        _ = try HelioDatabase(url: url, now: firstRun)
        let again = try HelioDatabase(url: url, now: now)
        #expect(try await again.firstRun() == Int(firstRun.timeIntervalSince1970))
        try await again.eraseAllData()
        #expect(try await again.firstRun() == Int(firstRun.timeIntervalSince1970))
    }
}
