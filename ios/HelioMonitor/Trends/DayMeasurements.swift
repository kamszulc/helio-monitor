import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

extension TrendKind {
    var measurementsTitle: String {
        switch self {
        case .recovery, .readiness, .energy, .sleepScore, .load, .form: localized(.Trends.partsTitle)
        default: localized(.Trends.rawTitle)
        }
    }
}

/// What the value of one day is made of, as the strap sent it.
struct DayMeasurements: Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: Int
        /// The time, or the name of a part.
        let title: String
        /// Nil: not measured.
        let value: String?
    }

    struct Section: Identifiable, Equatable, Sendable {
        let title: String
        var note: String?
        let rows: [Row]

        var id: String { title }

        init(_ title: String, note: String? = nil, _ rows: [(title: String, value: String?)]) {
            self.title = title
            self.note = note
            self.rows = rows.enumerated().map { Row(id: $0.offset, title: $0.element.title, value: $0.element.value) }
        }
    }

    let sections: [Section]

    /// Sections without a single row are left out.
    @concurrent static func load(
        _ kind: TrendKind, on day: DayNumber, from database: HelioDatabase, timeZone: TimeZone = .current
    ) async throws -> DayMeasurements {
        let reader = try await DayReader(kind: kind, day: day, database: database, timeZone: timeZone)
        return DayMeasurements(sections: try await reader.sections().filter { !$0.rows.isEmpty })
    }
}

private struct DayReader {
    typealias Section = DayMeasurements.Section

    let kind: TrendKind
    let day: DayNumber
    let database: HelioDatabase
    let timeZone: TimeZone
    let night: Night?
    /// Its evening belongs to this day, but its measurements to the next one.
    let nextNight: Night?

    init(kind: TrendKind, day: DayNumber, database: HelioDatabase, timeZone: TimeZone) async throws {
        self.kind = kind
        self.day = day
        self.database = database
        self.timeZone = timeZone
        let nights = try await database.nights(in: CalendarDay(day)...CalendarDay(day + 1))
        night = nights[CalendarDay(day)]
        nextNight = nights[CalendarDay(day + 1)]
    }

    func sections() async throws -> [Section] {
        switch kind {
        case .recovery: try await recovery()
        case .readiness, .energy, .sleepScore: try await score()
        case .sleep: try await sleep()
        case .hrv: try await nightly(.hrvRMSSD) { ($0.time, $0.milliseconds) }
        case .restingHeartRate: try await restingHeartRate()
        case .skinTemperature:
            try await nightly(.skinTemperature) { minute in minute.skinCelsius.map { (minute.time, $0) } }
        case .respiration: try await nightly(.breathRate) { ($0.time, Double($0.breathsPerMinute)) }
        case .spo2:
            try await nightly(.sleepSpO2) { ($0.time, Double($0.percent)) }
                + daily(.spo2, localized(.Trends.rawSingle)) { ($0.time, Double($0.percent)) }
        case .heartRate:
            try await daily(.activity, localized(.Trends.rawHeartRate)) { minute in
                minute.heartRate.map { (minute.time, Double($0)) }
            }
        case .stress: try await daily(.stress, localized(.Trends.rawWholeDay)) { ($0.time, Double($0.stress)) }
        case .steps:
            try await stepsFromZepp()
                + daily(.activity, localized(.Trends.rawStepMinutes), note: localized(.Trends.rawStepMinutesNote)) {
                    minute in
                    minute.steps.flatMap { $0 > 0 ? (minute.time, Double($0)) : nil }
                }
        case .load: try await load()
        case .form: try await form()
        }
    }

    // MARK: - Measurements

    private func row(_ sample: (time: Int, value: Double)) -> (title: String, value: String?) {
        (time(sample.time), kind.text(sample.value))
    }

    private func time(_ seconds: Int) -> String {
        SleepText.time(seconds, timeZone: timeZone)
    }

    private func daily<Record>(
        _ series: Series<Record>, _ title: String, note: String? = nil,
        _ sample: (Record) -> (time: Int, value: Double)?
    ) async throws -> [Section] {
        let records = try await database.records(series, on: CalendarDay(day))
        return [Section(title, note: note, records.compactMap(sample).map(row))]
    }

    /// First what the value of the day comes from. A night begins on the day before, so it is read by its times.
    private func nightly<Record>(
        _ series: Series<Record>, note: String = localized(.Trends.rawDayValueNote),
        _ sample: (Record) -> (time: Int, value: Double)?
    ) async throws -> [Section] {
        func range(_ night: Night?) -> Range<Int> {
            guard let night, night.sleepStart < night.sleepEnd else { return 0..<0 }
            return night.sleepStart..<night.sleepEnd
        }
        let asleep = try await database.records(series, in: range(night)).compactMap(sample)
        let others = try await database.records(series, on: CalendarDay(day)).compactMap(sample)
            .filter { !range(night).contains($0.time) && !range(nextNight).contains($0.time) }
        return [
            Section(localized(.Trends.rawAsleep), note: note, asleep.map(row)),
            Section(localized(.Trends.rawAwake), others.map(row)),
        ]
    }

    private func stepsFromZepp() async throws -> [Section] {
        let date = CalendarDay(day)
        guard let steps = try await database.importedSteps(in: date...date)[date] else { return [] }
        return [Section(localized(.Trends.rawZepp), [(localized(.Trends.rawWholeDay), kind.text(Double(steps)))])]
    }

    private func restingHeartRate() async throws -> [Section] {
        // Its title says that it is not where the value comes from.
        let strap = try await daily(.restingHeartRate, localized(.Trends.rawStrapResting)) {
            ($0.time, Double($0.heartRate))
        }
        let night = try await nightly(.activity, note: localized(.Trends.rawLowestNote)) { minute in
            minute.heartRate.map { (minute.time, Double($0)) }
        }
        // Heart rate of the day has its own trend.
        return night.prefix(1) + strap
    }

    private func sleep() async throws -> [Section] {
        guard let record = try await database.sleep(on: CalendarDay(day)) else { return [] }
        func stages(_ stages: [SleepStage]) -> [(title: String, value: String?)] {
            stages.map { (SleepText.times($0.start, $0.end, timeZone: timeZone), $0.kind.title) }
        }
        var sections: [Section] = []
        if let main = record.mainSleep {
            sections.append(
                Section(
                    localized(.Trends.rawNight),
                    [
                        (localized(.Trends.rawFellAsleep), time(main.start)),
                        (localized(.Trends.rawWokeUp), time(main.end)),
                    ]))
            sections.append(Section(localized(.Trends.rawStages), stages(main.stages)))
        }
        for (index, nap) in record.naps.enumerated() {
            sections.append(
                Section(
                    localized(.Trends.rawNap(number: index + 1)), note: localized(.Trends.rawNapNote),
                    [(localized(.Trends.rawNapTimes), SleepText.times(nap.start, nap.end, timeZone: timeZone))]
                        + stages(nap.stages)))
        }
        return sections
    }

    // MARK: - Parts of a result

    private func recovery() async throws -> [Section] {
        guard let recovery = try await database.recoveries(in: CalendarDay(day)...CalendarDay(day))[CalendarDay(day)]
        else { return [] }
        return [
            Section(
                localized(.Trends.rawRecovery), note: recovery.sentence,
                recovery.contributors.map { ($0.kind.title, $0.valueText) })
        ]
    }

    private func score() async throws -> [Section] {
        guard let indicator = kind.indicator else { return [] }
        let date = CalendarDay(day)
        let indicators = try await TodayIndicators.load(date, chart: [], from: database)
        guard indicators.hasValue(indicator) else { return [] }
        return [Section(localized(.Trends.rawScore), indicators.parts(indicator).map { ($0.title, $0.value) })]
    }

    private func load() async throws -> [Section] {
        guard let load = try await database.dailyLoads(in: CalendarDay(day)...CalendarDay(day))[CalendarDay(day)]
        else { return [] }
        return [
            Section(
                localized(.Trends.rawLoad),
                [
                    (localized(.Trends.rawLoadWorkouts), kind.text(load.workouts)),
                    (localized(.Trends.rawLoadEveryday), kind.text(load.everyday)),
                    (localized(.Trends.rawLoadHeartRateTime), TrendKind.sleep.text(Double(load.heartRateMinutes) / 60)),
                    (
                        localized(.Trends.rawLoadMissingTime),
                        TrendKind.sleep.text(Double(load.missingWorkoutMinutes) / 60)
                    ),
                ])
        ]
    }

    private func form() async throws -> [Section] {
        let days = CalendarDay(day - TrainingForm.historyDays)...CalendarDay(day)
        let loads = try await database.dailyLoads(in: days)
        guard let form = TrainingForm(before: day + 1, loads: Array(loads.values)) else { return [] }
        return [
            Section(
                localized(.Trends.rawForm), note: localized(.Trends.rawFormNote),
                [
                    (localized(.Trends.rawFormFitness), TrendKind.load.text(form.fitness)),
                    (localized(.Trends.rawFormFatigue), TrendKind.load.text(form.fatigue)),
                ])
        ]
    }
}
