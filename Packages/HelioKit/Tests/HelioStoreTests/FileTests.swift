import Foundation
import GRDB
import HelioLanguage
import HelioProtocol
import HelioTestSupport
import Testing

@testable import HelioStore

struct FileTests {
    @Test func dataSurvivesReopening() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        do {
            let database = try HelioDatabase(url: url)
            try await database.save(
                parsed(.activity([minute(midnight)]), next: midnight + 60), from: chunk(.activity), timeZone: warsaw)
        }
        let database = try HelioDatabase(url: url)
        #expect(try await database.records(.activity, on: day) == [minute(midnight)])
        #expect(try await database.cursor(.activity) == midnight + 60)
        let applied = try await database.writer.read { db in try Schema.migrator.appliedIdentifiers(db) }
        #expect(applied.contains("v1"))
    }

    @Test func filesAreProtectedAndNotBackedUp() async throws {
        #expect(HelioDatabase.fileProtection == .completeUntilFirstUserAuthentication)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try HelioDatabase(url: folder.appending(path: "helio.sqlite"))
        try await database.save(UserProfile(birthYear: 1980))
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files.sorted() == ["helio.sqlite", "helio.sqlite-shm", "helio.sqlite-wal"])
        for file in files {
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appending(path: file).path)
            print("protection of \(file): \(String(describing: attributes[.protectionKey]))")
            // The simulator does not report protection.
            if let protection = attributes[.protectionKey] as? FileProtectionType {
                #expect(protection == HelioDatabase.fileProtection)
            }
        }
    }

    @Test func eraseLeavesAnEmptyUsableDatabase() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        let database = try HelioDatabase(url: url)
        let mark: [UInt8] = Array("not in the file any more".utf8)
        try await database.save(
            parsed(.sleep([sleep(written: midnight, naps: 1)]), next: midnight, skipped: 1),
            from: chunk(.sleep, payload: mark), timeZone: warsaw)
        try await database.save(.success(workout(detail: detail())), nextCursor: midnight)
        try await database.save(UserProfile(birthYear: 1980))

        try await database.eraseAllData()
        #expect(try await database.contents().isEmpty)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).firstRange(of: Data(mark)) == nil)
        }
        try await database.save(UserProfile(birthYear: 1981))
        #expect(try await database.profile()?.birthYear == 1981)
    }

    @Test(.language(.polish)) func csvIsReadyForAPolishSpreadsheet() async throws {
        let database = try HelioDatabase()
        for (type, records) in SyncTests.everyKind {
            try await database.save(parsed(records, next: nil), from: chunk(type), timeZone: warsaw)
        }
        try await database.save(.success(workout(detail: detail())), nextCursor: 1)
        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: midnight, utcOffset: 3600, maximumHeartRate: 185, endTime: midnight + 60))
        #expect(try await database.addHeartRate([.init(time: midnight, bpm: 99)], toPhoneWorkoutAt: midnight))
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let files = try await database.exportCSV(to: folder)
        #expect(files.map(\.lastPathComponent) == CSVTable.allCases.map(\.fileName))
        func text(_ table: CSVTable) throws -> String {
            String(decoding: try Data(contentsOf: folder.appending(path: table.fileName)), as: UTF8.self)
        }
        #expect(
            try text(.skinTemperature)
                == "\u{FEFF}Czas UTC;Czas lokalnie;Przesunięcie od UTC [min];Temperatura skóry [°C];"
                + "Temperatura otoczenia [°C]\r\n2026-12-09 23:00:00;2026-12-10 00:00:00;60;34,56;\r\n")
        #expect(try text(.workouts).contains(";Bieganie;typ sportu z opaski;;;;\(WorkoutSport.name(for: 1));"))
        #expect(try text(.phoneWorkouts).contains("Rodzaj;Źródło rodzaju;"))
        #expect(try text(.sleepStages).contains("2026-12-10;drzemka 1;REM;"))
        #expect(try text(.workoutHeartRate).split(separator: "\r\n").count == 101)

        let before = CalendarDay(year: 2026, month: 12, day: 9)
        #expect(try await database.exportCSV(in: before...before, to: folder).isEmpty)
    }

    @Test(.language(.polish)) func madeUpDataSaysSoInEveryRow() async throws {
        let database = try HelioDatabase()
        for (type, records) in SyncTests.everyKind {
            try await database.save(parsed(records, next: nil), from: chunk(type), timeZone: warsaw)
        }
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try await database.exportCSV(to: folder, prefix: "przyklad-", mark: "dane przykładowe")
        #expect(!files.isEmpty)
        for file in files {
            #expect(file.lastPathComponent.hasPrefix("przyklad-"))
            let rows = String(decoding: try Data(contentsOf: file), as: UTF8.self).split(separator: "\r\n")
            #expect(rows[0].hasSuffix(";Uwaga"))
            #expect(rows.dropFirst().allSatisfy { $0.hasSuffix(";dane przykładowe") })
        }
    }

    @Test(.language(.polish)) func csvOfOtherValues() throws {
        let file = temporaryFolder().appendingPathExtension("csv")
        defer { try? FileManager.default.removeItem(at: file) }
        let output = try CSVFile(file, header: ["Dzień", "Średnia; dnia"])
        for index in 0..<10_000 { try output.append([.text("żółć"), index == 0 ? .missing : .number(48.25)]) }
        try output.append([.text("a"), .number(7)])
        try output.close()
        let rows = String(decoding: try Data(contentsOf: file), as: UTF8.self).split(separator: "\r\n")
        #expect(rows.count == 10_002)
        #expect(rows.prefix(3) == ["\u{FEFF}Dzień;\"Średnia; dnia\"", "żółć;", "żółć;48,25"])
        #expect(rows.last == "a;7")
    }

    @Test(.language(.english)) func csvIsReadyForAnEnglishSpreadsheet() async throws {
        let database = try HelioDatabase()
        for (type, records) in SyncTests.everyKind {
            try await database.save(parsed(records, next: nil), from: chunk(type), timeZone: warsaw)
        }
        try await database.save(.success(workout(detail: detail())), nextCursor: 1)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let files = try await database.exportCSV(to: folder, prefix: "sample-", mark: "sample data")
        #expect(files.map(\.lastPathComponent).contains("sample-skin-temperature.csv"))
        func text(_ name: String) throws -> String {
            String(decoding: try Data(contentsOf: folder.appending(path: "sample-\(name).csv")), as: UTF8.self)
        }
        #expect(
            try text("skin-temperature")
                == "\u{FEFF}Time UTC,Time local,UTC offset [min],Skin temperature [°C],"
                + "Ambient temperature [°C],Note\r\n2026-12-09 23:00:00,2026-12-10 00:00:00,60,34.56,,sample data\r\n")
        #expect(try text("sleep-stages").contains("2026-12-10,nap 1,REM,"))
        #expect(try text("workouts").contains("Type,Type source,"))
        #expect(try text("workouts").contains(",strap,"))
    }

    @Test(.language(Language(locale: Locale(identifier: "en_DE")))) func englishInAEuropeanRegionKeepsTheComma() throws
    {
        let file = temporaryFolder().appendingPathExtension("csv")
        defer { try? FileManager.default.removeItem(at: file) }
        let output = try CSVFile(file, header: ["Date"])
        try output.append([.number(48.25), .number(7)])
        try output.close()
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == "\u{FEFF}Date\r\n48,25;7\r\n")
    }

    @Test(.language(.polish)) func csvQuotesOnlyWhatNeedsIt() {
        #expect(CSVFormat.quoted("zażółć") == "zażółć")
        #expect(CSVFormat.quoted("a;b") == "\"a;b\"")
        #expect(CSVFormat.quoted("a\"b") == "\"a\"\"b\"")
    }
}
