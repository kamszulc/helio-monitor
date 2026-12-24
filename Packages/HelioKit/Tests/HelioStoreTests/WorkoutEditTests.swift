import Foundation
import GRDB
import HelioLanguage
import HelioProtocol
import HelioTestSupport
import Testing

@testable import HelioStore

struct WorkoutEditTests {
    private let start = midnight + 36_000

    private func filled() async throws -> HelioDatabase {
        let database = try HelioDatabase()
        try await database.save(.success(workout(detail: detail())), nextCursor: start + 1)
        return database
    }

    private func phoneWorkout(in database: HelioDatabase, from: Int, to: Int) async throws {
        try await database.startPhoneWorkout(
            PhoneWorkout(startTime: from, utcOffset: 3600, maximumHeartRate: nil, endTime: to))
        #expect(
            try await database.addHeartRate(
                (from..<to).map { .init(time: $0, bpm: $0 < from + 60 ? 100 : 150) }, toPhoneWorkoutAt: from))
    }

    @Test func theMostCertainSourceCounts() async throws {
        let database = try await filled()
        func kind() async throws -> WorkoutKindLabel? { try await database.workouts(in: day...day)[0].kind }
        #expect(try await kind() == WorkoutKindLabel(.running, .sport))
        try await database.setKind(.home, source: .place, of: .strap([start]))
        #expect(try await kind() == WorkoutKindLabel(.running, .sport))
        try await database.setKind(.bjj, source: .manual, of: .strap([start]))
        try await database.setKind(.gym, source: .place, of: .strap([start]))
        #expect(try await kind() == WorkoutKindLabel(.bjj, .manual))
        // Without a kind is a choice too.
        try await database.setKind(nil, source: .manual, of: .strap([start]))
        #expect(try await kind() == WorkoutKindLabel(nil, .manual))
        try await database.setKind(nil, source: .place, of: .strap([start]))
        #expect(try await database.workouts(in: day...day)[0].labels == [WorkoutKindLabel(nil, .manual)])
        #expect(try await !database.setKind(.bjj, source: .manual, of: .strap([start + 1])))
    }

    @Test func sportsOfTheStrap() {
        #expect(WorkoutKind(sport: 2) == .running)
        #expect(WorkoutKind(sport: 8) == .cycling)
        #expect(WorkoutKind(sport: 52) == .gym)
        #expect(WorkoutKind(sport: 17) == .other)
        for open in [WorkoutSport.detectedActivity, 5, 24, 9999] { #expect(WorkoutKind(sport: open) == nil) }
    }

    @Test func editsSurviveASync() async throws {
        let database = try await filled()
        try await database.setKind(.bjj, source: .manual, of: .strap([start]))
        try await database.setWindow(start + 60..<start + 600, of: .strap([start]))
        // The record is written anew, now with another length.
        try await database.save(.success(workout(detail: detail(), seconds: 1700)), nextCursor: start + 1)
        let stored = try #require(try await database.workouts(in: day...day).first)
        #expect(stored.summary.totalSeconds == 1700)
        #expect(stored.kind == WorkoutKindLabel(.bjj, .manual))
        #expect(stored.window == start + 60..<start + 600)

        try await database.deleteWorkout(strap: [start])
        try await database.save(.success(workout(detail: detail())), nextCursor: start + 1)
        #expect(try await database.workouts(in: day...day).map(\.isDeleted) == [true])
        try await database.eraseAllData()
        #expect(try await database.contents().isEmpty)
    }

    @Test func aPartOfAPhoneWorkout() async throws {
        let database = try HelioDatabase()
        try await phoneWorkout(in: database, from: start, to: start + 120)
        try await database.setWindow(start + 60..<start + 120, of: .phone(start))
        var stored = try #require(try await database.phoneWorkouts(in: day...day).first)
        #expect(stored.start == start + 60)
        #expect(stored.end == start + 120)
        #expect(stored.averageHeartRate == 150)
        try await database.setWindow(nil, of: .phone(start))
        stored = try #require(try await database.phoneWorkouts(in: day...day).first)
        #expect(stored.start == start)
        #expect(stored.averageHeartRate == 125)
    }

    @Test func aDeletedPhoneWorkoutDoesNotComeBackFromTheStrap() async throws {
        let database = try HelioDatabase()
        try await phoneWorkout(in: database, from: start - 60, to: start + 1700)
        try await database.setKind(.bjj, source: .manual, of: .phone(start - 60))
        try await database.deleteWorkout(phone: start - 60)
        #expect(try await database.contents().keys.sorted() == ["deleted_phone_workout"])
        try await database.save(.success(workout()), nextCursor: start + 1)
        // Only its beginning lies in the deleted one.
        try await database.save(.success(workout(at: start + 1650)), nextCursor: start + 1651)
        #expect(try await database.workouts(in: day...day).map(\.isDeleted) == [true, false])
    }

    @Test(.language(.polish)) func theExportHasKindsButNothingDeleted() async throws {
        let database = try await filled()
        let deleted = start + 10_000
        try await database.save(.success(workout(at: deleted)), nextCursor: deleted + 1)
        try await database.setKind(.bjj, source: .manual, of: .strap([start]))
        try await database.setWindow(start..<start + 600, of: .strap([start]))
        try await database.deleteWorkout(strap: [deleted])
        try await phoneWorkout(in: database, from: start, to: start + 60)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try await database.exportCSV([.workouts, .phoneWorkouts], to: folder)
        let rows = try files.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self).split(separator: "\r\n") }
        #expect(rows.map(\.count) == [2, 2])
        #expect(rows[0][1].contains(";BJJ;ręcznie;2026-12-10 10:00:00;2026-12-10 10:10:00;;"))
        #expect(rows[1][1].contains(";60;;;;;;0;"))
    }

    /// A database as the previous version left it.
    @Test func migrationKeepsWorkouts() async throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        do {
            let old = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(old, upTo: "phone_workout")
            try await old.write { [start] db in
                try db.execute(
                    sql: """
                        INSERT INTO workout (start_time, utc_offset, sport_type, total_seconds) VALUES (?, 3600, 4, 1800);
                        INSERT INTO phone_workout (start_time, utc_offset, end_time) VALUES (?, 3600, ?);
                        """, arguments: [start, start, start + 60])
            }
            try old.close()
        }
        let database = try HelioDatabase(url: url)
        let stored = try #require(try await database.workouts(in: day...day).first)
        #expect(stored.kind == WorkoutKindLabel(.cycling, .sport))
        #expect(try await database.phoneWorkouts(in: day...day).first?.labels.isEmpty == true)
        #expect(try await database.setKind(.bjj, source: .manual, of: .phone(start)))
        #expect(try await database.labels(ofPhoneWorkoutAt: start) == [WorkoutKindLabel(.bjj, .manual)])
    }

    @Test func aMarkIsKeptUntilItIsTakenBack() async throws {
        let database = try await filled()
        func company() async throws -> WorkoutCompany? { try await database.workouts(in: day...day)[0].company }
        #expect(try await company() == nil)
        try await database.setCompany(.partner, of: .strap([start]))
        // The record is written anew, now with another length, and the user cuts it.
        try await database.save(.success(workout(detail: detail(), seconds: 1700)), nextCursor: start + 1)
        try await database.setWindow(start + 60..<start + 600, of: .strap([start]))
        #expect(try await company() == .partner)
        try await database.setCompany(.alone, of: .strap([start]))
        #expect(try await company() == .alone)
        try await database.setCompany(nil, of: .strap([start]))
        #expect(try await company() == nil)
        #expect(try await database.contents()["workout_company"] == nil)
        #expect(try await !database.setCompany(.partner, of: .strap([start + 1])))
    }

    @Test func aDeletedWorkoutHasNoMark() async throws {
        let database = try await filled()
        try await phoneWorkout(in: database, from: start, to: start + 60)
        try await database.setCompany(.partner, of: .strap([start]))
        try await database.setCompany(.partner, of: .phone(start))
        try await database.deleteWorkout(phone: start, strap: [start])
        #expect(try await database.contents()["workout_company"] == nil)
        try await phoneWorkout(in: database, from: start, to: start + 60)
        try await database.setCompany(.alone, of: .phone(start))
        try await database.deletePhoneWorkout(startingAt: start)
        #expect(try await database.contents()["workout_company"] == nil)
    }

    /// The strap's row says the same as the phone's when both are of one workout.
    @Test(.language(.polish)) func theExportHasTheMark() async throws {
        let database = try await filled()
        let (other, unmarked) = (start + 10_000, start + 20_000)
        try await database.save(.success(workout(at: other)), nextCursor: other + 1)
        try await database.save(.success(workout(at: unmarked)), nextCursor: unmarked + 1)
        try await phoneWorkout(in: database, from: start - 60, to: start + 1700)
        // Only touches the last one.
        try await phoneWorkout(in: database, from: unmarked - 1700, to: unmarked + 60)
        // Never in the file.
        try await database.setPartnerName("Ania")
        try await database.setCompany(.partner, of: .phone(start - 60))
        try await database.setCompany(.partner, of: .phone(unmarked - 1700))
        try await database.setCompany(.alone, of: .strap([other]))
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let columns = try await database.exportCSV([.workouts, .phoneWorkouts], to: folder).map { file in
            let rows = String(decoding: try Data(contentsOf: file), as: UTF8.self).split(separator: "\r\n")
                .map { $0.split(separator: ";", omittingEmptySubsequences: false).map(String.init) }
            let column = try #require(rows[0].firstIndex(of: "Z kim"))
            return rows.dropFirst().map { $0[column] }
        }
        #expect(columns == [["Z partnerem", "Sam", ""], ["Z partnerem", "Z partnerem"]])
    }

    /// The version before the mark: everything stays and nothing is marked, not even as alone.
    @Test func migrationMarksNothing() async throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        do {
            let old = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(old, upTo: "kind_by_hour")
            try await old.write { [start] db in
                try db.execute(
                    sql: """
                        INSERT INTO workout (start_time, utc_offset, sport_type, total_seconds)
                            VALUES (:start, 3600, 4, 1800);
                        INSERT INTO phone_workout (start_time, utc_offset, end_time) VALUES (:start, 3600, :start + 1800);
                        INSERT INTO workout_kind (is_phone, start_time, source, kind) VALUES (0, :start, 'manual', 'bjj');
                        """, arguments: ["start": start])
            }
            try old.close()
        }
        let database = try HelioDatabase(url: url)
        let stored = try #require(try await database.workouts(in: day...day).first)
        #expect(stored.company == nil)
        #expect(stored.kind == WorkoutKindLabel(.bjj, .manual))
        #expect(try await database.phoneWorkouts(in: day...day).map(\.company) == [nil])
        #expect(try await database.setCompany(.partner, of: .phone(start)))
        #expect(try await database.phoneWorkouts(in: day...day).map(\.company) == [.partner])
    }

    /// The version with the hours and the partner in the code. `someone` stands for the key it had.
    @Test func migrationKeepsKindsOfTheHourAndMarks() async throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        let other = start + 10_000
        do {
            let old = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(old, upTo: "zepp_import")
            try await old.write { [start] db in
                for (time, kind) in [(start, "gym"), (other, "bjj")] {
                    try db.execute(
                        sql: """
                            INSERT INTO workout (start_time, utc_offset, sport_type, total_seconds)
                                VALUES (:time, 3600, 249, 1800);
                            INSERT INTO workout_kind (is_phone, start_time, source, kind) VALUES (0, :time, 'hour', :kind);
                            """, arguments: ["time": time, "kind": kind])
                }
                try db.execute(
                    sql: """
                        INSERT INTO phone_workout (start_time, utc_offset, end_time) VALUES (:start, 3600, :start + 60);
                        INSERT INTO workout_kind (is_phone, start_time, source, kind) VALUES (0, :start, 'manual', 'home');
                        INSERT INTO workout_company (is_phone, start_time, company)
                            VALUES (0, :start, 'someone'), (1, :start, 'someone'), (0, :start + 10000, 'alone');
                        """, arguments: ["start": start])
            }
            try old.close()
        }
        // Also when the app starts again.
        for _ in 0..<2 {
            let database = try HelioDatabase(url: url)
            let stored = try await database.workouts(in: day...day).sorted {
                $0.summary.startTime < $1.summary.startTime
            }
            #expect(
                stored.map(\.kind) == [WorkoutKindLabel(.home, .manual), WorkoutKindLabel(.bjj, .hourBeforeRules)])
            #expect(stored.first?.labels.contains(WorkoutKindLabel(.gym, .hourBeforeRules)) == true)
            #expect(stored.map(\.company) == [.partner, .alone])
            #expect(try await database.phoneWorkouts(in: day...day).map(\.company) == [.partner])
            #expect(try await database.hourRules().isEmpty)
            #expect(try await database.partnerName() == nil)
        }
    }

    @Test func theHoursAndThePartnerAreKeptUntilErased() async throws {
        let database = try HelioDatabase()
        let late = HourRule(start: 1400, end: 30, kind: .running)
        var early = HourRule(start: 300, end: 360, kind: .gym, name: "Hala Próbna")
        try await database.save(late)
        try await database.save(early)
        #expect(try await database.hourRules() == [early, late])
        early.end = 380
        try await database.save(early)
        try await database.deleteHourRule(late.id)
        #expect(try await database.hourRules() == [early])

        try await database.setPartnerName("  Ania ")
        #expect(try await database.partnerName() == "Ania")
        try await database.setPartnerName(" ")
        #expect(try await database.partnerName() == nil)
        try await database.setPartnerName("Ola")
        try await database.eraseAllData()
        #expect(try await database.partnerName() == nil)
        #expect(try await database.hourRules().isEmpty)
    }

    /// Only what the app once guessed goes.
    @Test func migrationForgetsGuessedKinds() async throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "helio.sqlite")
        let deleted = start + 10_000
        do {
            let old = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(old, upTo: "workout_places")
            try await old.write { [start] db in
                try db.execute(
                    sql: """
                        INSERT INTO workout (start_time, utc_offset, sport_type, total_seconds)
                            VALUES (:start, 3600, 4, 1800), (:deleted, 3600, 223, 1800);
                        INSERT INTO phone_workout (start_time, utc_offset, end_time) VALUES (:start, 3600, :start + 1800);
                        INSERT INTO workout_kind (is_phone, start_time, source, kind) VALUES
                            (0, :start, 'algorithm', 'running'), (0, :start, 'place', 'gym'), (0, :start, 'manual', NULL),
                            (1, :start, 'algorithm', 'bjj'), (1, :start, 'place', 'home');
                        INSERT INTO workout_window VALUES (0, :start, :start + 60, :start + 600);
                        INSERT INTO deleted_workout VALUES (:deleted);
                        """, arguments: ["start": start, "deleted": deleted])
            }
            try old.close()
        }
        let database = try HelioDatabase(url: url)
        let stored = try await database.workouts(in: day...day)
        #expect(
            Set(stored[0].labels.map(\.source)) == [.manual, .place]
                && stored[0].labels.contains(WorkoutKindLabel(.gym, .place)))
        #expect(stored[0].kind == WorkoutKindLabel(nil, .manual))
        #expect(stored[0].window == start + 60..<start + 600)
        #expect(stored.map(\.isDeleted) == [false, true])
        #expect(try await database.labels(ofPhoneWorkoutAt: start) == [WorkoutKindLabel(.home, .place)])
        let rows = try await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM workout_kind")
        }
        #expect(rows == 3)
    }
}
