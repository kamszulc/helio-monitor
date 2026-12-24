import Foundation
import HelioAnalytics
import HelioDemo
import HelioProtocol
import HelioSync
import SwiftUI
import Testing
import UIKit

@testable import HelioMonitor

private let warsaw = TimeZone(identifier: "Europe/Warsaw")!
/// 2026-12-23 00:00 in Warsaw.
private let midnight = 1_797_980_400
private let today = CalendarDay(epochSeconds: midnight, timeZone: warsaw)

/// Stages in minutes from midnight, `(kind, from, to)`.
private func sleep(
    _ stages: [(SleepStage.Kind, Int, Int)], from: Int = -60, to: Int = 420, rem: Int? = nil, light: Int? = nil,
    deep: Int? = nil, awake: Int? = nil, score: Int? = nil
) -> SleepRecord.MainSleep {
    SleepRecord.MainSleep(
        start: midnight + from * 60, end: midnight + to * 60, onBed: nil, offBed: nil,
        stages: stages.map { SleepStage(kind: $0, start: midnight + $1 * 60, end: midnight + $2 * 60) },
        averageHeartRate: nil, score: score, remMinutes: rem, lightMinutes: light, deepMinutes: deep,
        awakeMinutes: awake)
}

private func record(_ sleep: SleepRecord.MainSleep?, naps: [SleepRecord.Nap] = []) -> SleepRecord {
    SleepRecord(
        time: midnight + 8 * 3600, day: today, belongTime: midnight, version: 1, mainSleep: sleep, naps: naps)
}

private func night(_ record: SleepRecord?) -> SleepNight {
    SleepHistory(today: today, records: [record].compactMap(\.self), nights: [:]).night(on: today)
}

private func sum(_ stages: StageBreakdown) -> Int {
    stages.parts.compactMap(\.minutes).reduce(stages.withoutStage, +)
}

struct SleepLogicTests {
    @Test(.language(.polish)) func aNightAcrossMidnight() throws {
        #expect(today == CalendarDay(year: 2026, month: 12, day: 23))
        let main = sleep(
            [(.light, -60, 100), (.deep, 100, 200), (.awake, 200, 210), (.rem, 210, 420)], rem: 210, light: 160,
            deep: 100, awake: 10, score: 84)
        let night = night(record(main))
        let stages = try #require(night.stages)
        #expect(stages.asleep == 470)
        #expect(stages.parts.map(\.minutes) == [210, 160, 100])
        #expect(sum(stages) == stages.asleep)
        #expect(stages.awake == 10)
        #expect(stages.unrecorded == 0)
        #expect(night.strapScore == 84)
        #expect(SleepText.night(night.day, today: night.today) == "Noc z 22 na 23 grudnia")
        #expect(SleepText.times(main.start, main.end, timeZone: warsaw) == "23:00–7:00")
    }

    @Test(.language(.polish)) func aNightWithoutREM() throws {
        let night = night(record(sleep([(.light, -60, 300), (.deep, 300, 420)], light: 360, deep: 120, awake: 0)))
        let stages = try #require(night.stages)
        #expect(stages.parts.map(\.minutes) == [nil, 360, 120])
        #expect(!stages.knowsREM)
        #expect(sum(stages) == stages.asleep && stages.asleep == 480)
        #expect(night.stagesNote?.contains("nie wyróżniła fazy REM") == true)
    }

    @MainActor @Test func aGapIsNeitherAStageNorZero() throws {
        // The strap's totals: the hour nobody recorded is not sleep.
        let main = sleep(
            [(.light, -60, 100), (.deep, 160, 260), (.rem, 260, 420)], rem: 160, light: 160, deep: 100, awake: 0)
        let known = try #require(night(record(main)).stages)
        #expect(sum(known) == known.asleep && known.asleep == 420)
        #expect(known.unrecorded == 60)
        // Without totals the length is all there is, so the hour is sleep without a stage.
        let drawn = try #require(
            night(record(sleep(main.stages.map { ($0.kind, minute($0.start), minute($0.end)) }))).stages)
        #expect(drawn.asleep == 480 && sum(drawn) == 480)
        #expect(drawn.withoutStage == 60)
        #expect(drawn.unrecorded == 0)

        let chart = StageChart(sleep: main, showsREM: true)
        #expect(chart.changes.map(\.time) == [midnight + 260 * 60])
    }

    private func minute(_ time: Int) -> Int { (time - midnight) / 60 }

    @Test func contradictoryStagesAreNotShown() throws {
        // More light sleep than there was night.
        let stages = try #require(
            night(record(sleep([(.light, -60, 420), (.deep, 0, 420)], awake: 60))).stages)
        #expect(stages.asleep == 420)
        #expect(stages.parts.isEmpty)
        #expect(night(record(sleep([]))).stages == nil)
    }

    @Test(.language(.polish)) func noSleep() {
        let empty = SleepHistory(today: today, records: [], nights: [:])
        #expect(empty.days.isEmpty && empty.latestNight == nil)
        #expect(night(nil).stages == nil && night(nil).sleep == nil)
        #expect(night(record(nil)).debtText == "Brak danych")
        #expect(night(record(sleep([(.light, -60, 420)]))).strapScore == nil)
        #expect(SleepGap(isFirstNight: false, isToday: true, wasRead: false).canArrive)
        #expect(!SleepGap(isFirstNight: false, isToday: true, wasRead: true).canArrive)
        #expect(!SleepGap(isFirstNight: false, isToday: false, wasRead: false).canArrive)
    }

    @Test func daysHaveNoHoles() {
        let old = CalendarDay(DayNumber(today) - 3)
        let first = SleepRecord(
            time: midnight, day: old, belongTime: midnight, version: 1, mainSleep: sleep([(.light, -60, 420)]),
            naps: [])
        let history = SleepHistory(today: today, records: [first], nights: [:])
        #expect(history.days.map(\.day) == [20, 21, 22, 23])
        #expect(history.latestNight == old)
        #expect(history.minutesAsleep(on: today) == nil)
    }

    @Test(.language(.polish)) func debtNeedsSevenNightsAndCountsNaps() {
        /// 7 h every night, an hour short.
        func history(_ count: Int, nap: Int? = nil) -> SleepHistory {
            let main = sleep([(.light, 0, 420)], from: 0, light: 420, deep: 0, awake: 0)
            let days = (0..<count).map { DayNumber(today) - $0 }
            let naps = nap.map { [SleepRecord.Nap(stages: [], start: midnight, end: midnight + $0 * 60)] } ?? []
            return SleepHistory(
                today: today,
                records: days.map {
                    SleepRecord(
                        time: midnight, day: CalendarDay($0), belongTime: midnight, version: 1, mainSleep: main,
                        naps: naps)
                },
                nights: Dictionary(
                    uniqueKeysWithValues: days.map {
                        (CalendarDay($0), Night(NightInput(day: $0, sleep: SleepSession(main))))
                    }))
        }
        let few = history(6).night(on: today)
        #expect(few.debtMinutes == nil)
        #expect(few.debtNote.contains("Na razie: 6 nocy"))
        let enough = history(7).night(on: today)
        #expect((60...420).contains(enough.debtMinutes ?? 0))
        // Today's nap is still to count, the earlier ones repay their nights.
        #expect(history(7, nap: 60).night(on: today).debtText == "1 h")
    }

    @Test(.language(.polish)) func wording() {
        #expect(SleepText.shortDuration(462) == "7 h 42 min")
        #expect(SleepText.shortDuration(480) == "8 h")
        #expect(SleepText.shortDuration(0) == "0 min")
        #expect(SleepText.duration(302).spoken == "5 godzin 2 minuty")
        let today = CalendarDay(year: 2026, month: 12, day: 23)
        #expect(
            SleepText.night(CalendarDay(year: 2026, month: 12, day: 1), today: today)
                == "Noc z 30 listopada na 1 grudnia")
        #expect(
            SleepText.night(CalendarDay(year: 2025, month: 12, day: 23), today: today)
                == "Noc z 22 na 23 grudnia 2025")
        #expect(Measure.skinTemperature.text(34.25).contains(","))
    }

    @Test func traceBreaksWhereNothingWasMeasured() {
        let trace = NightTrace(
            [Sample(time: 0, value: 50), Sample(time: 60, value: 52), Sample(time: 3600, value: 48)], longestGap: 300)
        #expect(trace.points.map(\.value) == [50, 52, nil, 48])
        #expect(trace.lowest == 48 && trace.highest == 52)
        #expect(NightTrace([], longestGap: 300).lowest == nil)
    }
}

/// Real results of the sample scenarios, and every state of the screen laid out without looking at it.
@MainActor @Suite(.timeLimit(.minutes(2))) struct SleepScreenTests {
    /// Small and large phone.
    private static let widths: [CGFloat] = [375, 440]
    private static let sizes: [DynamicTypeSize] = [.large, .accessibility5]

    private func history(_ scenario: DemoScenario) async throws -> (AppData, SleepHistory) {
        let data = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
        return (data, try await SleepHistory.load(from: data))
    }

    /// Lays out `view` on each phone and text size; what does not fit makes it wider than the phone.
    private func expectFits(_ view: some View, _ name: String) {
        for width in Self.widths {
            for size in Self.sizes {
                let content = view.dynamicTypeSize(size).frame(maxWidth: .infinity)
                let controller = UIHostingController(rootView: content)
                let fitted = controller.sizeThatFits(in: CGSize(width: width - 2 * DS.Spacing.screen, height: 20_000))
                #expect(fitted.width <= width - 2 * DS.Spacing.screen + 0.5, "\(name) \(width) \(size)")
                #expect(fitted.height > 0, "\(name) \(width) \(size)")
            }
        }
    }

    @Test func stagesAddUpOnEveryNight() async throws {
        for scenario in DemoScenario.recentCases {
            let (_, history) = try await history(scenario)
            #expect(history.days.isEmpty == (scenario == .firstDay))
            for day in history.days {
                let night = history.night(on: day)
                guard let stages = night.stages else { continue }
                #expect(sum(stages) == stages.asleep, "\(scenario) \(day)")
                #expect(stages.asleep == night.night?.minutesAsleep)
            }
        }
    }

    @Test(.language(.polish)) func vitalsAgainstTheNorm() async throws {
        let (data, history) = try await history(.goodNight)
        let night = history.night(on: history.today)
        let vitals = try #require(night.vitals)
        #expect(night.debtMinutes != nil)
        for measure in NightVitals.measures {
            let reading = try #require(vitals.reading(measure), "\(measure)")
            #expect(reading.norm != nil, "\(measure)")
            let trace = try await NightTrace.load(measure, of: vitals.night, from: data.database)
            let (lowest, highest) = (try #require(trace.lowest), try #require(trace.highest))
            let value = try #require(reading.norm?.value)
            #expect((lowest...highest).contains(value), "\(measure)")
        }
        #expect(vitals.reading(.hrv)?.norm?.status == .above)

        // Too few nights for a norm, then a night without HRV and temperature.
        let (_, short) = try await self.history(.fiveNights)
        #expect(short.night(on: short.today).vitals?.reading(.hrv)?.footnote == "norma po 7 nocach")
        let (_, gaps) = try await self.history(.missingData)
        let partial = try #require(gaps.night(on: gaps.today).vitals)
        #expect(partial.reading(.hrv) == nil && partial.reading(.skinTemperature) == nil)
        #expect(partial.reading(.restingHeartRate)?.footnote == "bez porównania")
        #expect(partial.note?.contains("za mało pomiarów HRV") == true)
    }

    /// Numbers wrap inside a word instead of widening the row, so `expectFits` alone would miss them.
    @Test func numbersStayOnOneLine() async throws {
        let width = Self.widths[0] - 2 * DS.Spacing.screen
        func natural(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.fixedSize().dynamicTypeSize(.accessibility5))
                .sizeThatFits(in: CGSize(width: 20_000, height: 20_000)).width
        }
        #expect(natural(MeasureValue(reading: SleepText.duration(642), font: DS.Typography.valueLarge)) <= width)
        let (_, history) = try await history(.goodNight)
        let vitals = try #require(history.night(on: history.today).vitals)
        for measure in NightVitals.measures {
            #expect(natural(MeasureValue(reading: vitals.reading(measure))) <= width, "\(measure)")
        }
    }

    @Test func missingLastNight() async throws {
        let (_, history) = try await history(.staleSync)
        #expect(history.days.last == history.today)
        #expect(history.night(on: history.today).sleep == nil)
        let latest = try #require(history.latestNight)
        #expect(latest < history.today)
        #expect(history.night(on: latest).sleep != nil)
    }

    @Test func nightsFitEveryPhoneAndTextSize() async throws {
        for scenario in [DemoScenario.goodNight, .weakNight, .fiveNights, .missingData, .staleSync] {
            let (data, history) = try await history(scenario)
            for day in history.days.suffix(4) {
                let night = history.night(on: day)
                expectFits(SleepNightView(night: night), "\(scenario) \(day)")
            }
            guard let vitals = history.latestNight.flatMap({ history.night(on: $0).vitals }) else { continue }
            for measure in NightVitals.measures {
                let trace = try await NightTrace.load(measure, of: vitals.night, from: data.database)
                expectFits(NightMeasureView(measure: measure, vitals: vitals, trace: trace), "\(measure)")
            }
        }
        let nap = SleepRecord.Nap(stages: [], start: midnight + 50_000, end: midnight + 52_000)
        let states: [(String, SleepRecord?)] = [
            ("no record", nil), ("no sleep", record(nil, naps: [nap])), ("no stages", record(sleep([]))),
            ("no REM", record(sleep([(.light, -60, 300), (.deep, 330, 420)], score: 71))),
        ]
        for (name, record) in states { expectFits(SleepNightView(night: night(record)), name) }
    }

    /// The whole screen in a window, on every scenario, so a missing environment value or a bad chart shows up.
    @Test(arguments: DemoScenario.recentCases) func wholeScreen(_ scenario: DemoScenario) async throws {
        let (data, history) = try await history(scenario)
        let hasLastNight = history.night(on: history.today).sleep != nil
        let strap = try #require(await StrapModel.demo(data))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (size, frame) in [
            (DynamicTypeSize.large, CGSize(width: 440, height: 956)), (.accessibility5, .init(width: 375, height: 667)),
        ] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: frame)
            window.rootViewController = UIHostingController(
                rootView: SleepScreen().environment(\.appData, data).environment(strap).dynamicTypeSize(size))
            window.isHidden = false
            // Longer than the empty screen: the nights were loaded and laid out.
            var scroll: UIScrollView?
            for _ in 0..<(hasLastNight ? 200 : 20) {
                try await Task.sleep(for: .milliseconds(25))
                window.layoutIfNeeded()
                scroll = window.scrollViews.max { $0.contentSize.height < $1.contentSize.height }
                if hasLastNight, (scroll?.contentSize.height ?? 0) > frame.height { break }
            }
            let main = try #require(scroll, "\(scenario) \(size)")
            #expect(main.contentSize.width <= frame.width + 0.5, "\(scenario) \(size)")
            if hasLastNight { #expect(main.contentSize.height > frame.height, "\(scenario) \(size)") }
            window.isHidden = true
        }
    }
}

extension UIView {
    fileprivate var scrollViews: [UIScrollView] {
        ([self as? UIScrollView].compactMap(\.self)) + subviews.flatMap(\.scrollViews)
    }
}
