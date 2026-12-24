import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import HelioTestSupport
import Testing

struct KindDemoTests {
    @Test func everyMarkIsShown() async throws {
        let trainings = try await demo(.goodNight).makeDatabase().strapTrainings(in: day(30)...day(0)).trainings
        #expect(Set(trainings.map(\.company)) == [.partner, .alone, nil])
    }

    /// The sample data shows a kind from every source, and trainings without any.
    @Test(.language(.polish)) func kindsComeFromEverySource() async throws {
        let database = try await demo(.goodNight).makeDatabase()
        let trainings = try await database.strapTrainings(in: day(89)...day(0)).trainings
        #expect(Set(trainings.map { $0.kind?.source }) == [.manual, .sport, .place, .hour, nil])
        let byHour = try #require(trainings.first { $0.kind?.source == .hour })
        let offset = byHour.records[0].summary.utcOffset
        #expect(try await database.hourRuleName(ofTrainingAt: byHour.start, utcOffset: offset) == "Hala Próbna")
        let last = try #require(trainings.last { $0.records.count == 2 })
        #expect(last.kind == WorkoutKindLabel(.bjj, .place))
        let time = last.start..<(try #require(last.training.end))
        #expect(try await database.place(during: time, now: morning)?.name == "Klub")
    }
}
