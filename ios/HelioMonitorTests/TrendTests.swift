import Foundation
import HelioAnalytics
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import Testing

@testable import HelioMonitor

private let warsaw = TimeZone(identifier: "Europe/Warsaw")!
private let clock = DayClock(timeZone: warsaw)
/// 2026-12-10, 9:41 in Warsaw.
private let morning = Date(timeIntervalSince1970: 1_796_892_060)
private let today = DayNumber(year: 2026, month: 12, day: 10)

private func appData(_ scenario: DemoScenario) async throws -> AppData {
    try await .demo(DemoData(scenario, now: morning, timeZone: warsaw))
}

private func history(_ data: AppData, days: Int? = TrendHistory.shownDays) async throws -> TrendHistory {
    try await .load(from: data.database, now: morning, shownDays: days, timeZone: warsaw)
}

private func hrv(_ values: [Double?]) -> TrendSeries {
    let days = values.enumerated().map { index, value in
        let day = today - (values.count - 1 - index)
        return TrendDay(day: day, date: clock.noon(of: day), value: value)
    }
    return TrendSeries(kind: .hrv, days: days, norm: nil)
}

@Suite struct TrendHistoryTests {
    @Test func everyMeasureHasATrendAndANorm() async throws {
        let history = try await history(try await appData(.goodNight))
        #expect(history.today == today)
        for kind in TrendKind.allCases {
            let series = history.series(kind)
            #expect(series.latest != nil, "\(kind)")
            #expect(series.days.count >= 90)
            #expect(series.days.last?.day == today)
            #expect(zip(series.days, series.days.dropFirst()).allSatisfy { $0.day + 1 == $1.day })
            #expect((series.norm == nil) == (kind == .form), "\(kind)")
            if let norm = series.norm {
                #expect(norm.lowerBound < norm.upperBound && norm.lowerBound >= 0)
                let days = series.days.compactMap(\.fullValue)
                #expect(days.contains { norm.contains($0) }, "\(kind)")
            }
        }
    }

    /// The strap was off from the evening of day -57 to that of day -54, and all day yesterday.
    @Test func daysWithoutDataAreGaps() async throws {
        let history = try await history(try await appData(.missingData))
        for kind in TrendKind.allCases {
            let series = history.series(kind)
            #expect(series.day(today - 56)?.value == nil, "\(kind)")
            #expect(!series.runs.contains { run in run.contains { $0.day == today - 56 } })
            for run in series.runs {
                #expect(zip(run, run.dropFirst()).allSatisfy { $0.day + 1 == $1.day })
                #expect(run.allSatisfy { $0.fullValue != nil })
            }
        }
        for kind in [TrendKind.hrv, .skinTemperature] { #expect(history.series(kind).day(today)?.value == nil) }
        for kind in [TrendKind.heartRate, .steps, .load, .form] {
            // It was put on again late in the evening, which is no whole day.
            #expect(history.series(kind).day(today - 1)?.fullValue == nil, "\(kind)")
        }
    }

    @Test func theNormIsTheOneRecoveryComparesWith() async throws {
        let data = try await appData(.goodNight)
        let history = try await history(data)
        let recovery = try #require(
            try await data.database.recoveries(in: CalendarDay(today)...CalendarDay(today)).values.first)
        let pairs: [(TrendKind, Recovery.Contributor.Kind)] = [
            (.restingHeartRate, .restingHeartRate), (.skinTemperature, .skinTemperature),
            (.respiration, .breathingRate), (.spo2, .bloodOxygen),
        ]
        for (kind, contributor) in pairs {
            let usual = try #require(recovery.contributor(contributor)?.usual)
            let norm = try #require(history.series(kind).norm)
            if kind != .spo2 { #expect(abs((norm.lowerBound + norm.upperBound) / 2 - usual) < 0.001, "\(kind)") }
        }
        let usual = try #require(recovery.contributor(.hrv)?.usual)
        let norm = try #require(history.series(.hrv).norm)
        #expect(abs((norm.lowerBound * norm.upperBound).squareRoot() - usual) < 0.001)
    }

    /// "Dziś" and "Trendy" may not disagree about what is usual.
    @Test(arguments: [DemoScenario.goodNight, .weakNight, .missingData])
    func theNormIsTheOneOnToday(_ scenario: DemoScenario) async throws {
        let data = try await appData(scenario)
        let history = try await history(data)
        let day = try await TodayDay.load(from: data.database, now: morning, timeZone: warsaw)
        let kinds: [TrendKind] = [.sleep, .hrv, .restingHeartRate, .respiration, .spo2, .stress, .steps]
        for kind in kinds {
            let chart = try #require(kind.measure.flatMap { day.charts[$0] })
            let ours = try #require(history.series(kind).norm)
            let theirs = try #require(chart.norm)
            #expect(abs(ours.lowerBound - theirs.lowerBound) < 1e-9, "\(kind)")
            #expect(abs(ours.upperBound - min(theirs.upperBound, kind.limits.upperBound)) < 1e-9, "\(kind)")
        }
    }

    @Test func unfinishedDaysDoNotCount() async throws {
        let data = try await appData(.goodNight)
        let history = try await history(data)
        for kind in [TrendKind.steps, .heartRate, .stress, .load] {
            let last = try #require(history.series(kind).day(today))
            #expect(last.value != nil && last.isPartial && last.note != nil, "\(kind)")
            #expect(history.series(kind).summary(in: today...today) == nil)
        }
        #expect(history.series(.sleep).day(today)?.isPartial == false)
        let loads = try await data.database.dailyLoads(in: CalendarDay(today - 60)...CalendarDay(today))
        for load in loads.values where !load.isWorn { #expect(history.series(.form).day(load.day)?.value == nil) }
        let yesterday = try #require(
            TrainingForm(
                before: today,
                loads: Array(
                    try await data.database.dailyLoads(
                        in: CalendarDay(today - 91)...CalendarDay(today)
                    ).values)))
        #expect(history.series(.form).day(today - 1)?.value == yesterday.form)
    }

    @Test func fewNightsHaveNoNormAndNoScore() async throws {
        let few = try await history(try await appData(.fiveNights))
        #expect(few.series(.recovery).isEmpty)
        #expect(few.series(.hrv).latest != nil && few.series(.hrv).norm == nil)
        #expect(few.series(.hrv).days.count == 90)
        #expect(try await history(try await appData(.firstDay)).series(.hrv).isEmpty)
        let empty = try await TrendHistory.load(from: HelioDatabase(), now: morning, timeZone: warsaw)
        #expect(empty.isEmpty)
    }
}

@Suite struct TrendPeriodTests {
    private func series(from first: DayNumber, _ value: (DayNumber) -> Double?) -> TrendSeries {
        let days = (first.rawValue...today.rawValue).map { number in
            let day = DayNumber(rawValue: number)
            return TrendDay(day: day, date: DayClock().noon(of: day), value: value(day))
        }
        return TrendSeries(kind: .hrv, days: days, norm: nil)
    }

    /// 2026-12-10 is a Thursday: four days of this week against Monday to Thursday of the last one.
    @Test(.language(.polish)) func theRunningPeriodIsComparedWithTheSamePart() {
        let week = CalendarPeriod(.week, containing: today)
        let series = series(from: today - 20) { $0 >= today - 3 ? 50 : $0 >= today - 6 ? 90 : 40 }
        #expect(series.previousSummary(of: week, today: today)?.days == 4)
        #expect(series.comparison(of: week, today: today) == "+10 ms wobec tej samej części poprzedniego tygodnia")
        let last = week.moved(by: -1, today: today)
        #expect(series.previousSummary(of: last, today: today)?.days == 7)
        #expect(series.comparison(of: last, today: today)?.hasSuffix("wobec poprzedniego tygodnia") == true)
    }

    @Test(.language(.polish)) func theFirstWeekHasNothingToCompareWith() {
        let week = CalendarPeriod(.week, containing: today)
        let series = series(from: today - 2) { _ in 40 }
        #expect(series.comparison(of: week, today: today) == "Brak danych z poprzedniego tygodnia do porównania")
        #expect(series.comparison(of: week.moved(by: -1, today: today), today: today) == nil)
        #expect(series.points(in: week).count == 3)
    }

    /// One point a week; a week without a value stays a hole.
    @Test func aYearIsDrawnAsAveragesOfWeeks() {
        let year = CalendarPeriod(.year, containing: today)
        let monday = today - today.weekday
        let series = series(from: monday - 21) { day in
            day >= monday - 14 && day < monday - 7 ? nil : Double(day.weekday)
        }
        let points = series.points(in: year)
        #expect(points.map(\.day) == [monday - 21, monday - 14, monday - 7, monday])
        #expect(points.map(\.value) == [3, nil, 3, 1.5])
        #expect(series.points(in: year.moved(by: -1, today: today)).isEmpty)
    }

    @Test(.language(.polish)) func workoutsOfAPeriodWithoutDataAreNotZero() {
        let month = CalendarPeriod(.month, containing: today)
        let none = WorkoutTrendPeriod([], period: month, today: today, earliest: today - 5)
        #expect(none.previous == nil)
        #expect(none.comparison(month, today: today) == "Brak danych z poprzedniego miesiąca do porównania")
        let tracked = WorkoutTrendPeriod([], period: month, today: today, earliest: today - 100)
        #expect(tracked.previous?.count == 0)
    }

    @Test func aClockChangeMovesNoDay() {
        let change = DayNumber(year: 2026, month: 10, day: 25)
        for offset in -2...2 { #expect(clock.day(of: clock.start(of: change + offset)) == change + offset) }
        #expect(clock.start(of: change + 1).timeIntervalSince(clock.start(of: change)) == 25 * 3600)
    }
}

@Suite struct TrendTextTests {
    @Test(.language(.polish)) func valuesInPolish() {
        #expect(TrendKind.sleep.text(7.7) == "7 h 42 min")
        #expect(TrendKind.skinTemperature.text(34.56) == "34,6 °C")
        #expect(TrendKind.form.text(3.4) == "+3")
        #expect(TrendKind.form.text(-0.2) == "0")
        #expect(TrendKind.form.text(-12) == "−12")
        #expect(TrendKind.sleep.text(7.0...8.5) == "od 7 h do 8 h 30 min")
        #expect(TrendKind.hrv.text(41.2...55.4) == "41–55 ms")
        #expect(TrendKind.steps.reading(2).spoken == "2 kroki")
        #expect(TrendKind.hrv.reading(0).spoken == "0 milisekund")
        // 55.4 is shown as 55, so it is within 41-55.
        #expect(TrendKind.hrv.reading(55.4, norm: 41...55).norm?.status == .within)
        #expect(
            Wording.days(clock.noon(of: today - 29), clock.noon(of: today), timeZone: warsaw) == "11 lis – 10 gru")
        #expect(Wording.day(clock.noon(of: today), timeZone: warsaw) == "czwartek, 10 grudnia")
    }

    @MainActor @Test(.language(.polish)) func theReadingFollowsTheChosenDay() {
        // Monday 30 November to Sunday 6 December.
        let series = hrv([40, nil, 50, 60, nil, 45, 47, 1, 1, 1, 1])
        let week = CalendarPeriod(.week, containing: today - 7)
        func reading(_ chosen: DayNumber?) -> TrendReading {
            TrendReading(series: series, period: week, today: today, chosen: chosen)
        }
        let average = reading(nil)
        #expect(average.title == "Średnia, 30 listopada – 6 grudnia")
        #expect(average.reading?.parts.first?.number == "48")
        #expect(average.status == "Zakres 40–60 ms, 5 z 7 dni")
        let gap = reading(today - 9)
        #expect(gap.reading == nil)
        #expect(gap.status == "Tego dnia nic nie zmierzono")
        #expect(reading(today - 7).reading?.parts.first?.number == "60")
    }

    @Test func gapsSplitTheLine() {
        let series = hrv([nil, 1, 2, nil, 3])
        #expect(series.runs.map { $0.map(\.value) } == [[1, 2], [3]])
        #expect(series.summary(in: today - 1...today - 1) == nil)
        #expect(series.summary(in: today - 400...today + 5)?.days == 3)
        #expect(series.days(in: today + 1...today + 5).isEmpty)
    }
}

@Suite struct DayMeasurementsTests {
    @Test func everyMeasureHasRawMeasurements() async throws {
        let data = try await appData(.goodNight)
        for kind in TrendKind.allCases {
            let day = kind == .form ? today - 1 : today
            let found = try await DayMeasurements.load(kind, on: day, from: data.database, timeZone: warsaw)
            #expect(!found.sections.isEmpty, "\(kind)")
            #expect(Set(found.sections.map(\.id)).count == found.sections.count)
        }
    }

    @Test(.language(.polish)) func theNightListIsWhatTheValueComesFrom() async throws {
        let data = try await appData(.goodNight)
        let night = try #require(
            try await data.database.nights(in: CalendarDay(today)...CalendarDay(today)).values.first)
        let samples = try await data.database.records(.breathRate, in: night.sleepStart..<night.sleepEnd)
        let found = try await DayMeasurements.load(.respiration, on: today, from: data.database, timeZone: warsaw)
        #expect(found.sections.first?.title == "Podczas snu")
        #expect(found.sections.first?.rows.count == samples.count)
    }

    @Test func aDayWithoutTheStrapIsEmpty() async throws {
        let data = try await appData(.missingData)
        for kind in TrendKind.allCases where kind != .recovery && kind != .form {
            let found = try await DayMeasurements.load(kind, on: today - 56, from: data.database, timeZone: warsaw)
            #expect(found.sections.isEmpty, "\(kind)")
        }
    }
}

/// One at a time: the last test empties the folder all exports share.
@Suite(.serialized) struct ExportTests {
    private func rows(_ url: URL) throws -> [String] {
        String(decoding: try Data(contentsOf: url), as: UTF8.self).components(separatedBy: "\r\n").filter {
            !$0.isEmpty
        }
    }

    @Test func everyTableBelongsToAMeasure() {
        let all = ExportRequest(kinds: Set(TrendKind.allCases), span: .all)
        #expect(all.tables == CSVTable.allCases)
    }

    @Test(.language(.polish)) func workoutsOfThePhoneAreExportedAndMarked() async throws {
        let data = try await appData(.goodNight)
        let start = Int(morning.timeIntervalSince1970) - 7200
        var workout = PhoneWorkout(startTime: start, utcOffset: 3600, maximumHeartRate: 180)
        try await data.database.startPhoneWorkout(workout)
        let readings = (0..<60).map { PhoneWorkout.HeartRate(time: start + $0, bpm: 120) }
        #expect(try await data.database.addHeartRate(readings, toPhoneWorkoutAt: start))
        workout.endTime = start + 60
        #expect(try await data.database.updatePhoneWorkout(workout))
        let files = try #require(
            try await ExportFiles.make(ExportRequest(kinds: [.load], span: .week), from: data, timeZone: warsaw))
        defer { files.remove() }
        for name in ["treningi-telefon.csv", "treningi-telefon-tetno.csv"] {
            let url = try #require(files.urls.first { $0.lastPathComponent == "dane-przykladowe-\(name)" })
            let rows = try rows(url)
            #expect(rows.count > 1 && rows.dropFirst().allSatisfy { $0.hasSuffix(";dane przykładowe") })
        }
    }

    @Test(.language(.polish), arguments: TrendKind.allCases) func everyMeasureCanBeExported(_ kind: TrendKind)
        async throws
    {
        let data = try await appData(.goodNight)
        let files = try #require(
            try await ExportFiles.make(ExportRequest(kinds: [kind], span: .month), from: data, timeZone: warsaw))
        defer { files.remove() }
        let daily = try rows(try #require(files.urls.first))
        #expect(daily.count > 20 && daily.count <= 31)
        #expect(daily[0].hasPrefix("\u{FEFF}Dzień;\(kind.column);"))
        #expect(daily.last?.hasPrefix("2026-12-10;") == true)
        for url in files.urls {
            #expect(url.lastPathComponent.hasPrefix("dane-przykladowe-"))
            let rows = try rows(url)
            #expect(rows[0].hasSuffix(";Uwaga"))
            #expect(rows.dropFirst().allSatisfy { $0.hasSuffix(";dane przykładowe") })
            if url != files.urls[0], !url.lastPathComponent.contains("wartosci") {
                #expect(rows[0].contains(" UTC") && rows[0].contains(" lokalnie"))
            }
            let protection = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
            // The simulator does not report protection.
            if let protection = protection as? FileProtectionType { #expect(protection == .complete) }
        }
    }

    /// Missing is an empty field.
    @Test(.language(.polish)) func gapsStayEmpty() async throws {
        let request = ExportRequest(kinds: [.sleep, .hrv, .steps], span: .quarter)
        let files = try #require(
            try await ExportFiles.make(request, from: try await appData(.missingData), timeZone: warsaw))
        defer { files.remove() }
        let daily = try rows(files.urls[0])
        #expect(daily[0].contains("Dzień;Sen [min];HRV w nocy [ms];Kroki;Niepełne wartości"))
        #expect(!daily.contains { $0.hasPrefix("2026-10-15;") })
        let last = try #require(daily.last).split(separator: ";", omittingEmptySubsequences: false)
        #expect(last[0] == "2026-12-10" && last[2] == "")
        #expect(last[1] != "" && last[1] != "0")
    }

    @Test func realDataIsNotMarkedAndSampleDataAlwaysIs() async throws {
        #expect(try await AppData.rehearsal().isSample)
        #expect(try await appData(.firstDay).isSample)
        #expect(try AppData.empty().isSample == false)
    }

    @Test func nothingIsLeftBehind() async throws {
        ExportFiles.removeAll()
        let nothing = try await ExportFiles.make(
            ExportRequest(kinds: [.hrv], span: .week), from: try AppData.empty(), timeZone: warsaw)
        #expect(nothing == nil)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: ExportFiles.parent.path)) ?? [] == [])
        let data = try await appData(.fiveNights)
        let request = ExportRequest(kinds: [.steps], span: .all)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ExportFiles.make(request, from: data)
        }
        await #expect(throws: (any Error).self) { try await cancelled.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: ExportFiles.parent.path) == [])
        let files = try #require(try await ExportFiles.make(request, from: data))
        files.remove()
        #expect(!FileManager.default.fileExists(atPath: files.folder.path))
        _ = try await ExportFiles.make(request, from: data)
        ExportFiles.removeAll()
        #expect(!FileManager.default.fileExists(atPath: ExportFiles.parent.path))
    }
}
