import Foundation
import HelioAnalytics
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI
import Testing

@testable import HelioMonitor

/// The import from Zepp on sample data: files made up here.
@MainActor @Suite struct ImportTests {
    private let now = DemoLaunch.now()
    private var today: DayNumber { DayClock().day(of: now) }

    private func folder(days: Int = 10, back: Int = 400) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "ImportTests-\(UUID().uuidString)")
        try DemoZeppExport(last: CalendarDay(today - back), days: days).write(to: folder)
        return folder
    }

    private func imported(_ url: URL, into data: AppData) async throws -> ImportModel {
        let model = ImportModel(data: data, strap: nil)
        model.read([url])
        await model.finishWork()
        guard case .ready(_, let expected) = model.step else {
            Issue.record("not read")
            return model
        }
        #expect(expected.hasChanges)
        model.save()
        await model.finishWork()
        guard case .saved(_, let outcome) = model.step else {
            Issue.record("not saved")
            return model
        }
        #expect(outcome == expected)
        try await data.database.updateDailyResults(now: now)
        try await data.database.updateKinds(now: now)
        return model
    }

    @Test(.language(.polish)) func importedDaysAreInTheListAndTheTrends() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: now))
        let url = try folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try await imported(url, into: data)

        let days = today - 409...today - 400
        let entries = try await WorkoutHistory.load(from: data, days: days).entries
        #expect(!entries.isEmpty)
        for entry in entries {
            #expect(entry.isImported && entry.source == "z Zepp" && entry.kind != nil)
            #expect(entry.averageHeartRate != nil && entry.calories != nil)
            let record = try await WorkoutRecord.load(entry, from: data.database)
            #expect(record.hasHeartRate)
            let facts = WorkoutRecordView(entry: entry, record: record).facts.map(\.title)
            #expect(facts.contains("Kalorie według Zepp") && !facts.contains("Bez pomiaru"))
            #expect(!facts.contains { $0.contains("opaski") })
            #expect(WorkoutText.deletion(entry).contains("ponownym imporcie"))
        }
        #expect(entries.contains { ($0.distanceMetres ?? 0) > 6000 })

        let history = try await TrendHistory.load(from: data.database, now: now, shownDays: nil)
        #expect(try #require(history.earliest) <= today - 409)
        let day = today - 405
        let steps = try #require(history.series(.steps).day(day))
        #expect(steps.fullValue != nil && steps.note == "Według Zepp.")
        #expect(history.series(.sleep).day(day)?.note == "Według Zepp.")
        #expect(history.series(.restingHeartRate).day(day)?.fullValue != nil)
        let heartRate = try #require(history.series(.heartRate).day(day))
        #expect(heartRate.value != nil && heartRate.isPartial)
        for kind in [TrendKind.hrv, .stress, .recovery, .load, .form, .energy, .spo2] {
            #expect(history.series(kind).day(day)?.value == nil, "\(kind)")
        }
        // Between the import and the strap nobody measured anything.
        #expect(history.series(.steps).day(today - 300)?.value == nil)
        let measured = try await DayMeasurements.load(.steps, on: day, from: data.database)
        #expect(measured.sections.map(\.title) == ["Według Zepp"])

        let night = try await SleepHistory.load(from: data).night(on: CalendarDay(day))
        #expect(night.isImported && night.stagesNote?.contains("opask") == false)

        model.remove()
        for _ in 0..<1_000 where model.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.step == .choosing && model.totals == nil)
        #expect(try await WorkoutHistory.load(from: data, days: days).entries.isEmpty)
    }

    /// The export was made before the day was over.
    @Test func todaysStepsAreThoseOfTheStrap() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: .now))
        let today = CalendarDay(epochSeconds: Int(data.now.timeIntervalSince1970), timeZone: .current)
        func steps() async throws -> TrendDay? {
            try await TrendHistory.load(from: data.database, now: data.now).series(.steps).day(DayNumber(today))
        }
        let before = try #require(try await steps())
        #expect(before.value != nil && before.isPartial)
        try await data.database.save(ImportedHistory(dailySteps: [today: 99_999]))
        #expect(try await steps() == before)
    }

    /// Both counted the same minutes, so their calories do not add up.
    @Test func aRecordWithinAnImportedWorkoutAddsNoCalories() async throws {
        let database = try HelioDatabase()
        let start = 1_796_830_000
        try await database.save(
            .success(
                StrapWorkout(
                    summary: WorkoutSummary(
                        startTime: start + 600, utcOffset: 3600, sportType: WorkoutSport.detectedActivity,
                        sportSubtype: nil, totalSeconds: 900, exerciseSeconds: nil, calories: 90,
                        averageHeartRate: 130, maximumHeartRate: 150, minimumHeartRate: 90,
                        aerobicTrainingEffect: nil, anaerobicTrainingEffect: nil, trainingLoad: nil, vo2Max: nil,
                        steps: nil), detail: nil, detailRetryCursor: nil)), nextCursor: start)
        try await database.save(
            ImportedHistory(workouts: [
                ImportedWorkout(startTime: start, utcOffset: 3600, sport: 16, seconds: 5400, calories: 700)
            ]))
        let day = CalendarDay(epochSeconds: start, timeZone: .current)
        let trainings = try await database.strapTrainings(in: day...day)
        let entries = WorkoutHistory(phone: [], strap: trainings).entries
        #expect(entries.count == 1 && entries.first?.strap.count == 2)
        #expect(entries.first?.calories == nil && entries.first?.activeSeconds == 5400)
    }

    @Test func readingCanBeStopped() async throws {
        let data = try AppData.empty()
        let url = try folder(days: 60)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = ImportModel(data: data, strap: nil)
        model.read([url])
        model.stop()
        await model.finishWork()
        #expect(model.step == .choosing)
        #expect(try await data.database.firstDataDay() == nil)
    }

    @Test(.language(.polish)) func wording() {
        func export(_ history: ImportedHistory = .init(), archives: [String] = [], unknown: [String] = []) -> ZeppExport
        {
            ZeppExport(
                history: history, skippedRows: 1234, unknownFiles: unknown, unusedFiles: [], archives: archives)
        }
        let zip = ImportText.nothing(export(archives: ["a.zip"]), ImportOutcome())
        #expect(zip?.title == "Najpierw rozpakuj plik ZIP")
        #expect(ImportText.nothing(export(unknown: ["a.csv"]), ImportOutcome())?.title == "Nie ma tu danych do importu")
        let known = export(ImportedHistory(dailySteps: [CalendarDay(today): 1]))
        #expect(ImportText.nothing(known, ImportOutcome())?.title == "Nie ma nic nowego")
        let rows = ImportText.leftOut(export(unknown: ["a.csv", "b.csv"]), ImportOutcome())
        #expect(rows.map(\.title) == ["Nieczytelne wiersze", "Pliki, których nie rozpoznajemy"])
        #expect(rows.last?.value == "a.csv, b.csv")
        #expect(WorkoutText.distance(850) == "850 m" && WorkoutText.distance(5240) == "5,2 km")
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5]) func screens(_ size: DynamicTypeSize) async throws {
        let data = try await AppData.demo(DemoData(.fiveNights, now: now))
        let url = try folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = ImportModel(data: data, strap: nil)
        try await show(ImportContent(model: model, isSample: true), data, size)
        model.read([url])
        await model.finishWork()
        try await show(ImportContent(model: model, isSample: true), data, size)
        model.save()
        await model.finishWork()
        try await show(ImportContent(model: model, isSample: true), data, size)
        try await show(ImportScreen(), data, size)
    }

    private func show(_ view: some View, _ data: AppData, _ size: DynamicTypeSize) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let screen = NavigationStack { view }.environment(\.appData, data).dynamicTypeSize(size)
        let controller = UIHostingController(rootView: screen)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!controller.view.subviews.isEmpty)
        window.isHidden = true
    }
}
