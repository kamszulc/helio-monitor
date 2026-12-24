import Foundation
import HelioProtocol
import HelioStore
import Testing

@testable import HelioSync

/// Files made up here, with the columns that people described. No real export was seen.
struct ZeppFolder {
    let url = URL.temporaryDirectory.appending(path: "ZeppTests-\(UUID().uuidString)")

    init(_ files: [String: String]) throws {
        for (name, text) in files { try add(name, Data(text.utf8)) }
    }

    func add(_ name: String, _ data: Data) throws {
        let file = url.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    func read(timeZone: TimeZone = warsaw) async throws -> ZeppExport {
        defer { try? FileManager.default.removeItem(at: url) }
        return try await ZeppExport.read([url], timeZone: timeZone, now: Date(timeIntervalSince1970: 1_800_000_000))
    }
}

func utc(_ text: String) -> Int {
    Int(try! Date(text, strategy: .iso8601).timeIntervalSince1970)
}

@Suite struct ZeppParserTests {
    private func read(_ files: [String: String]) async throws -> ZeppExport {
        try await ZeppFolder(files).read()
    }

    // MARK: - Workouts

    @Test func workoutsAreReadByColumnsInAnyOrder() async throws {
        let usual = """
            type,startTime,sportTime(s),maxPace(/meter),minPace(/meter),distance(m),avgPace(/meter),calories(kcal)
            1,2025-01-14 17:00:00+0000,1800,0.3,0.4,5000.5,0.36,320.4
            52,2025-01-15 07:00:00+0000,3600,0,0,0,0,0
            """
        let other = """
            \u{FEFF}"calories(kcal)";"new column";"type";"distance(m)";"startTime";"sportTime(s)"\r
            "320,4";"x";"1";"5000,5";"2025-01-14T18:00:00+01:00";"1800"\r
            "";"";"52";"null";"1736924400000";"3600"\r
            """
        let first = try await read(["SPORT/SPORT_1.csv": usual])
        let second = try await read(["renamed.CSV": other])
        #expect(first == second)
        #expect(
            first.history.workouts == [
                ImportedWorkout(
                    startTime: utc("2025-01-14T17:00:00Z"), utcOffset: 3600, sport: 1, seconds: 1800, calories: 320,
                    distanceMetres: 5000.5),
                // 0 kcal and 0 m are not measurements.
                ImportedWorkout(
                    startTime: utc("2025-01-15T07:00:00Z"), utcOffset: 3600, sport: 52, seconds: 3600),
            ])
        #expect(first.skippedRows == 0)
    }

    @Test func brokenRowsAreCountedAndTheRestIsRead() async throws {
        let export = try await read([
            "SPORT.csv": """
            type,startTime,sportTime(s),distance(m),calories(kcal)
            1,yesterday,1800,1,1
            1,2025-02-31 10:00:00+0000,1800,1,1
            1,2025-02-01 10:00:00+0000,,1,1
            1,2025-02-01 10:00:00+0000,-5,1,1
            ,2025-02-01 10:00:00+0000,1800,1,1
            1,2099-02-01 10:00:00+0000,1800,1,1
            1,2025-02-01 10:00:00+0000,1800,1,1,extra,fields
            1
            1,2025-02-01 12:00:00+0000,1800,"1,1
            1,2025-02-02 10:00:00+0000,1800,bad,bad
            """
        ])
        #expect(export.skippedRows == 8)
        // An open quote costs its own fields only.
        #expect(export.history.workouts.map(\.seconds) == [1800, 1800])
        #expect(export.history.workouts.last?.calories == nil)
        #expect(export.history.workouts.last?.distanceMetres == nil)
    }

    @Test func sportsNobodyIsSureOfStayUnnamed() {
        #expect(WorkoutSport.id(fromZepp: 1) == 1)
        #expect(WorkoutSport.id(fromZepp: 52) == 52)
        // 18 is football for the strap, nobody said what it is in an export.
        for number in [0, 2, 18, 140, 999] {
            let sport = WorkoutSport.id(fromZepp: number)
            #expect(!WorkoutSport.isKnown(sport))
            #expect(WorkoutSport.zeppNumber(of: sport) == number)
            #expect(WorkoutKind(sport: sport) == nil)
        }
        #expect(WorkoutKind(sport: WorkoutSport.id(fromZepp: 6)) == nil)
    }

    // MARK: - Files

    @Test func otherFilesAreNamedAndNotRead() async throws {
        let export = try await read([
            "BODY/BODY_1.csv": "time,weight,height,bmi\n2025-01-01 10:00:00+0000,80,180,24\n",
            "NEW/NEW_1.csv": "foo,bar\n1,2\n", "EMPTY.csv": "", "export.zip": "PK", "readme.txt": "hello",
        ])
        #expect(export.history.isEmpty)
        #expect(export.unknownFiles.sorted() == ["EMPTY.csv", "NEW_1.csv"])
        #expect(export.unusedFiles == ["BODY_1.csv"])
        #expect(export.archives == ["export.zip"])
        #expect(export.skippedRows == 0)
    }

    @Test func missingFileIsUnknown() async throws {
        let missing = URL.temporaryDirectory.appending(path: "nothing-\(UUID().uuidString).csv")
        let export = try await ZeppExport.read([missing], timeZone: warsaw)
        #expect(export.unknownFiles == [missing.lastPathComponent])
    }

    @Test func aFileInUTF16IsRead() async throws {
        let folder = try ZeppFolder([:])
        try folder.add("A.csv", #require("date,steps\n2025-01-14,4000\n".data(using: .utf16)))
        #expect(try await folder.read().history.dailySteps.values.map(\.self) == [4000])
    }

    @Test func readingCanBeCancelled() async throws {
        let folder = try ZeppFolder(["A.csv": "date,steps\n2025-01-14,4000\n"])
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ZeppExport.read([folder.url], timeZone: warsaw)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: - Days and minutes

    @Test func daysWithoutStepsHaveNoSteps() async throws {
        let export = try await read([
            "ACTIVITY.csv":
                "date,steps,distance,runDistance,calories\n2025-01-14,4000,3000,0,90\n2025-01-15,0,0,0,0\n2025-01-16,,,,\n"
        ])
        #expect(export.history.dailySteps == [CalendarDay(year: 2025, month: 1, day: 14): 4000])
        #expect(export.skippedRows == 0)
    }

    @Test func heartRateIsReadInLocalTime() async throws {
        let export = try await read([
            "AUTO.csv":
                "date,time,heartRate\n2025-01-14,07:05,61\n2025-07-14,07:05:30,62\n2025-01-14,07:06,0\n2025-01-14,07:07,250\n",
            // UTC, by hand. Its minute 06:05 is taken by the automatic one.
            "HAND.csv":
                "time,heartRate\n2025-01-14 06:05:20+0000,90\n2025-01-14 08:00:10+0000,70\n2025-01-14 08:00:50+0000,73\n",
        ])
        #expect(
            export.history.minutes == [
                ImportedMinute(time: utc("2025-01-14T06:05:00Z"), utcOffset: 3600, heartRate: 61, steps: nil),
                ImportedMinute(time: utc("2025-01-14T08:00:00Z"), utcOffset: 3600, heartRate: 72, steps: nil),
                ImportedMinute(time: utc("2025-07-14T05:05:00Z"), utcOffset: 7200, heartRate: 62, steps: nil),
            ])
        // Only the impossible one: 0 means that nothing was measured.
        #expect(export.skippedRows == 1)
    }

    @Test func clockChanges() async throws {
        let export = try await read([
            "AUTO.csv": """
            date,time,heartRate
            2025-03-30,01:59,60
            2025-03-30,02:30,61
            2025-03-30,03:00,62
            2025-10-26,01:59,63
            2025-10-26,02:30,64
            2025-10-26,02:30,65
            2025-10-26,03:00,66
            """
        ])
        // 02:30 did not exist in spring, and was there twice in autumn.
        #expect(export.skippedRows == 1)
        #expect(
            export.history.minutes.map(\.time) == [
                utc("2025-03-30T00:59:00Z"), utc("2025-03-30T01:00:00Z"), utc("2025-10-25T23:59:00Z"),
                utc("2025-10-26T00:30:00Z"), utc("2025-10-26T01:30:00Z"), utc("2025-10-26T02:00:00Z"),
            ])
        #expect(export.history.minutes.map(\.heartRate) == [60, 62, 63, 64, 65, 66])
    }

    // MARK: - Sleep

    private static let nights = """
        date,deepSleepTime,shallowSleepTime,wakeTime,start,stop,REMTime,naps
        2025-01-15,90,240,10,2025-01-14 22:00:00+0000,2025-01-15 05:00:00+0000,80,"[{\\"a\\":1,\\"b\\":2}]"
        2025-01-16,0,0,0,2025-01-15 23:00:00+0000,2025-01-15 23:00:00+0000,0,
        2025-01-17,90,240,10,2025-01-17 05:00:00+0000,2025-01-16 22:00:00+0000,80,
        2025-01-18,5400,14400,600,2025-01-17 22:00:00+0000,2025-01-18 05:00:00+0000,4800,
        2025-01-15,0,30,0,2025-01-15 13:00:00+0000,2025-01-15 13:30:00+0000,0,
        """

    @Test func nights() async throws {
        let export = try await read(["SLEEP.csv": Self.nights])
        let nights = export.history.nights
        // The one that ends before it starts.
        #expect(export.skippedRows == 1)
        #expect(nights.map(\.day.day) == [15, 18])
        let first = try #require(nights.first?.mainSleep)
        #expect(first.start == utc("2025-01-14T22:00:00Z") && first.end == utc("2025-01-15T05:00:00Z"))
        #expect(
            [first.deepMinutes, first.lightMinutes, first.remMinutes, first.awakeMinutes] == [90, 240, 80, 10])
        #expect(first.score == nil && first.averageHeartRate == nil && first.stages.isEmpty)
        #expect(nights[0].naps.map { $0.end - $0.start } == [1800])
        // Not minutes, so their length says nothing.
        let second = try #require(nights.last?.mainSleep)
        #expect(second.deepMinutes == nil && second.lightMinutes == nil && second.awakeMinutes == nil)
    }

    @Test func stagesBelongToTheNightThatEndedOnTheirDate() async throws {
        let export = try await read([
            "SLEEP.csv": Self.nights,
            "SLEEP_MINUTE.csv": """
            date,time,stage,hr,respiratory_rate
            2025-01-15,23:00,LIGHT,55,14
            2025-01-15,23:01,LIGHT,54,14
            2025-01-15,23:01,DEEP,54,14
            2025-01-15,00:30,DEEP,50,13
            2025-01-15,12:00,LIGHT,50,13
            2025-01-15,00:31,OTHER,50,13
            2025-02-20,00:31,REM,50,13
            """,
        ])
        let sleep = try #require(export.history.nights.first?.mainSleep)
        #expect(
            sleep.stages == [
                SleepStage(
                    kind: .light, start: utc("2025-01-14T22:00:00Z"), end: utc("2025-01-14T22:02:00Z")),
                SleepStage(kind: .deep, start: utc("2025-01-14T23:30:00Z"), end: utc("2025-01-14T23:31:00Z")),
            ])
        // The heart rate of the night is only here.
        #expect(export.history.minutes.map(\.heartRate) == [55, 54, 50])
        // Outside of the night, an unknown stage, a night that is not there, and the inverted one.
        #expect(export.skippedRows == 4)
    }
}
