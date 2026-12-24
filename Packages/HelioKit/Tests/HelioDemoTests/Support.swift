import Foundation
import HelioAnalytics
import HelioProtocol
import HelioStore
import HelioSync
import Testing

@testable import HelioDemo

let warsaw = TimeZone(identifier: "Europe/Warsaw")!
/// 2026-12-10, 9:41 in Warsaw.
let morning = Date(timeIntervalSince1970: 1_796_892_060)
let today = DayNumber(year: 2026, month: 12, day: 10)

func demo(_ scenario: DemoScenario, seed: UInt64 = DemoData.defaultSeed, now: Date = morning) -> DemoData {
    DemoData(scenario, seed: seed, now: now, timeZone: warsaw)
}

func day(_ back: Int) -> CalendarDay {
    CalendarDay(epochSeconds: (today - back).rawValue * 86_400, timeZone: .gmt)
}

/// The daily results of a demo database, read the way the screens read them.
struct DemoResults {
    let database: HelioDatabase
    let nights: [CalendarDay: Night]
    let loads: [CalendarDay: DailyLoad]
    let recoveries: [CalendarDay: Recovery]

    init(_ scenario: DemoScenario) async throws {
        database = try await demo(scenario).makeDatabase()
        let days = day(200)...day(0)
        nights = try await database.nights(in: days)
        loads = try await database.dailyLoads(in: days)
        recoveries = try await database.recoveries(in: days)
    }

    func recovery(_ back: Int = 0) throws -> Recovery { try #require(recoveries[day(back)]) }
}
