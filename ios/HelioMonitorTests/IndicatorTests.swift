import Foundation
import HelioDemo
import Testing

@testable import HelioMonitor

@Suite struct IndicatorTests {
    @Test(arguments: DemoScenario.recentCases)
    func everyScoreHasAValueOrSaysWhatIsMissing(_ scenario: DemoScenario) async throws {
        let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
        let day = try await TodayDay.load(from: data.database, now: data.now)
        let results = day.indicators
        let sleep = try #require(results.sleepScore)
        #expect(sleep.value != nil || sleep.withheld?.text.isEmpty == false)
        let readiness = try #require(results.readiness)
        #expect(readiness.score != nil || day.readinessMessage?.isEmpty == false)
        let energy = try #require(results.energy)
        #expect(energy.latest != nil || energy.atWake != nil || energy.withheld != nil)
        #expect(try !#require(results.loadFocus).summary.isEmpty)
        let fitness = try #require(results.vo2Max)
        #expect(fitness.sourceText != nil || fitness.withheld?.text.isEmpty == false)
        for indicator in Indicator.allCases where results.hasValue(indicator) {
            let parts = results.parts(indicator)
            #expect(!parts.isEmpty, "\(indicator)")
            #expect(Set(parts.map(\.id)).count == parts.count, "\(indicator)")
        }
    }

    @Test(.language(.polish)) func aNewStrapSaysHowManyNightsReadinessNeeds() async throws {
        let data = try await AppData.demo(DemoData(.fiveNights, now: DemoLaunch.now()))
        let day = try await TodayDay.load(from: data.database, now: data.now)
        #expect(day.readinessMessage?.contains("5 z 7") == true)
    }

    @Test(.language(.polish)) func everyScoreIsExplained() {
        for indicator in Indicator.allCases {
            #expect(!indicator.explanation.isEmpty && !indicator.method.isEmpty)
        }
        #expect(Indicator.loadFocus.method.joined().contains("zaniża"))
    }

    @Test func theNewColoursAreReadable() {
        for indicator in Indicator.allCases {
            #expect(indicator.tint.contrast(with: DS.Palette.surface) >= 4.5, "\(indicator)")
        }
    }
}
