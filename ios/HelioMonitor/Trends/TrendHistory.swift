import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// One day of one measure.
struct TrendDay: Identifiable, Equatable, Sendable {
    let day: DayNumber
    /// Noon of that day, the middle of its place on the chart.
    let date: Date
    /// Nil: no data. A gap in the chart, never 0.
    var value: Double?
    /// The value does not stand for a whole day. It is shown apart and left out of averages and the norm.
    var isPartial = false
    /// What to know about the value.
    var note: String?

    var id: DayNumber { day }
    /// Nil also for a partial day.
    var fullValue: Double? { isPartial ? nil : value }
}

/// All days of one measure up to today, oldest first and without holes in the calendar.
struct TrendSeries: Equatable, Sendable {
    let kind: TrendKind
    let days: [TrendDay]
    /// The usual range today, from the 60 days before it. Nil while there are too few of them.
    let norm: ClosedRange<Double>?
    /// Days in a row with a full value: what a line may connect.
    let runs: [[TrendDay]]

    init(kind: TrendKind, days: [TrendDay], norm: ClosedRange<Double>?) {
        self.kind = kind
        self.days = days
        self.norm = norm
        runs = days.split { $0.fullValue == nil }.map(Array.init)
    }

    var latest: TrendDay? { days.last { $0.value != nil } }
    var isEmpty: Bool { latest == nil }

    func day(_ day: DayNumber) -> TrendDay? {
        guard let first = days.first?.day else { return nil }
        let index = day.rawValue - first.rawValue
        return days.indices.contains(index) ? days[index] : nil
    }

    func days(in range: ClosedRange<DayNumber>) -> ArraySlice<TrendDay> {
        guard let first = days.first?.day else { return [] }
        let lower = max(range.lowerBound.rawValue - first.rawValue, 0)
        let upper = min(range.upperBound.rawValue - first.rawValue, days.count - 1)
        return lower <= upper ? days[lower...upper] : []
    }

    /// Nil when no day in `range` has a full value.
    func summary(in range: ClosedRange<DayNumber>) -> TrendSummary? {
        let values = days(in: range).compactMap(\.fullValue)
        guard let low = values.min(), let high = values.max() else { return nil }
        return TrendSummary(average: values.reduce(0, +) / Double(values.count), range: low...high, days: values.count)
    }
}

struct TrendSummary: Equatable {
    let average: Double
    let range: ClosedRange<Double>
    /// How many days the average is made of.
    let days: Int
}

/// Everything the trends show, read from the database once.
struct TrendHistory: Sendable {
    /// Half a year: what the export of a part and the tests read. The screens read everything.
    static let shownDays = 180
    /// A series reaches at least this far back, when there is that much.
    private static let minimumDays = 90

    let today: DayNumber
    /// First day with any measurement. Nil without one.
    let earliest: DayNumber?
    private let series: [TrendKind: TrendSeries]

    func series(_ kind: TrendKind) -> TrendSeries {
        series[kind] ?? TrendSeries(kind: kind, days: [], norm: nil)
    }

    var isEmpty: Bool { series.values.allSatisfy(\.isEmpty) }

    /// - Parameter shownDays: Nil for everything there is.
    @concurrent static func load(
        from database: HelioDatabase, now: Date, shownDays: Int? = shownDays, timeZone: TimeZone = .current
    ) async throws -> TrendHistory {
        let clock = DayClock(timeZone: timeZone)
        let today = clock.day(of: now)
        // The first day on the chart also needs the days its form is made of.
        let earliest = shownDays.map { today - ($0 + TrainingForm.historyDays) } ?? DayNumber(rawValue: 0)
        let records = try await Records(database, days: earliest...today)
        let shown = shownDays.map { today - ($0 - 1) } ?? records.firstDay ?? today
        let first = max(shown, min(records.firstDay ?? today, today - (minimumDays - 1)))
        let dates = (first.rawValue...today.rawValue).map { number in
            let day = DayNumber(rawValue: number)
            return (day: day, noon: clock.noon(of: day))
        }
        return TrendHistory(
            today: today,
            earliest: records.firstDay,
            series: Dictionary(
                uniqueKeysWithValues: TrendKind.allCases.map { kind in
                    let days = dates.map { records.day($0.day, noon: $0.noon, of: kind, today: today) }
                    return (kind, TrendSeries(kind: kind, days: days, norm: records.norm(of: kind, today: today)))
                }))
    }
}

/// Stored results and daily summaries by day.
private struct Records {
    let today: DayNumber
    let nights: [DayNumber: Night]
    /// Without those clearly off, which do not shape a norm.
    let usualNights: [Night]
    let recoveries: [DayNumber: Recovery]
    let loads: [DayNumber: DailyLoad]
    let readiness: [DayNumber: TrainingReadiness]
    let energies: [DayNumber: Energy]
    let sleepScores: [DayNumber: SleepScore]
    let summaries: [Metric: [DayNumber: DailySummary]]
    let forms: [DayNumber: Double]
    /// Days on which the strap was worn long enough for the metric, by the same rule as on "Dziś".
    let worn: [Metric: Set<DayNumber>]
    let importedNights: Set<DayNumber>
    /// Days on which most of the heart rate is from a Zepp export.
    let importedDays: Set<DayNumber>
    /// Of whole days, as Zepp counted them.
    let importedSteps: [DayNumber: Double]

    init(_ database: HelioDatabase, days: ClosedRange<DayNumber>) async throws {
        today = days.upperBound
        let range = CalendarDay(days.lowerBound)...CalendarDay(days.upperBound)
        let recoveries = try await database.recoveries(in: range)
        let nights = try await database.nights(in: range)
        usualNights = nights.usual(recoveries)
        self.nights = Self.byNumber(nights)
        self.recoveries = Self.byNumber(recoveries)
        loads = Self.byNumber(try await database.dailyLoads(in: range))
        readiness = Self.byNumber(try await database.trainingReadiness(in: range))
        energies = Self.byNumber(try await database.energies(in: range))
        sleepScores = Self.byNumber(try await database.sleepScores(in: range))
        var summaries: [Metric: [DayNumber: DailySummary]] = [:]
        for (metric, days) in try await database.dailySummaries(
            of: [.heartRate, .stress, .steps, .restingHeartRate], in: range)
        {
            summaries[metric] = Dictionary(uniqueKeysWithValues: days.map { (DayNumber($0.day), $0) })
        }
        self.summaries = summaries
        // Today is not over, so it cannot be compared with whole days.
        worn = summaries.mapValues { days in
            Set(TodayDay.worn(days.values.filter { $0.day < range.upperBound }).map { DayNumber($0.day) })
        }
        importedNights = Set(try await database.importedNights().map { DayNumber($0) })
        importedDays = Set(
            Self.byNumber(try await database.importedHeartRateMinutes(in: range)).filter { day, minutes in
                minutes * 2 > summaries[.heartRate]?[day]?.count ?? 0
            }.keys)
        importedSteps = Self.byNumber(try await database.importedSteps(in: range)).mapValues(Double.init)
        // Only days that changed it: any other day would draw a flat line where nothing was measured.
        let all = loads
        forms = loads.filter(\.value.isWorn).compactMapValues { load in
            let recent = (0...TrainingForm.historyDays).reversed().compactMap { all[load.day - $0] }
            return TrainingForm(before: load.day + 1, loads: recent)?.form
        }
    }

    private static func byNumber<Value>(_ values: [CalendarDay: Value]) -> [DayNumber: Value] {
        Dictionary(uniqueKeysWithValues: values.map { (DayNumber($0), $1) })
    }

    /// Recoveries exist for every day since the first record, measured or not.
    var firstDay: DayNumber? {
        [
            nights.keys.min(), loads.keys.min(), summaries.values.compactMap { $0.keys.min() }.min(),
            importedSteps.keys.min(),
        ]
        .compactMap(\.self).min()
    }

    func day(_ day: DayNumber, noon: Date, of kind: TrendKind, today: DayNumber) -> TrendDay {
        guard let value = value(of: kind, on: day), value.isFinite else { return TrendDay(day: day, date: noon) }
        var result = TrendDay(day: day, date: noon, value: value)
        switch kind {
        case .sleep: if importedNights.contains(day) { result.note = localized(.Trends.noteZepp) }
        case .recovery, .energy, .sleepScore, .skinTemperature, .respiration, .spo2: break
        case .readiness:
            if day == today {
                result.isPartial = true
                result.note = localized(.Trends.noteDayOngoing)
            }
        case .hrv, .restingHeartRate:
            if kind == .restingHeartRate, importedNights.contains(day), nights[day]?.shortfalls == [.rmssd] {
                // An export has no HRV, which does not make its heart rate worse.
                result.note = localized(.Trends.noteFromZeppHeartRate)
            } else if nights[day]?.isValid == false {
                result.isPartial = true
                result.note = localized(.Trends.noteTooFewInNight)
            } else if kind == .restingHeartRate, nights[day]?.restingHeartRate == nil {
                result.note = localized(.Trends.noteByStrap)
            }
        case .heartRate, .stress, .steps, .load, .form:
            if kind == .steps, stepsFromZepp(on: day) != nil {
                result.note = localized(.Trends.noteZepp)
                return result
            }
            let isWorn = metric(of: kind).map { worn[$0]?.contains(day) ?? false } ?? (loads[day]?.isWorn ?? false)
            if day == today {
                result.isPartial = true
                result.note = localized(.Trends.noteDayOngoing)
            } else if kind == .heartRate, importedDays.contains(day) {
                // More at night than by day, so the average is lower than the strap's would be.
                result.isPartial = true
                result.note =
                    localized(.Trends.noteZeppSparse)
            } else if !isWorn {
                result.isPartial = true
                result.note = localized(.Trends.noteNotWorn)
            } else if kind == .load || kind == .form, let missing = loads[day]?.missingWorkoutMinutes, missing > 0 {
                result.note = localized(.Trends.noteMissingHeartRate(count: missing))
            }
        }
        return result
    }

    private func metric(of kind: TrendKind) -> Metric? {
        switch kind {
        case .heartRate: .heartRate
        case .stress: .stress
        case .steps: .steps
        default: nil
        }
    }

    /// Nil when the strap counted the day itself, and for today, which was not over when the export was made.
    private func stepsFromZepp(on day: DayNumber) -> Double? {
        if day == today, summaries[.steps]?[day] != nil { return nil }
        return worn[.steps]?.contains(day) == true && !importedDays.contains(day) ? nil : importedSteps[day]
    }

    private func value(of kind: TrendKind, on day: DayNumber) -> Double? {
        switch kind {
        case .recovery: recoveries[day]?.score.map(Double.init)
        case .readiness: readiness[day]?.score.map(Double.init)
        case .energy: energies[day]?.atWake.map(Double.init)
        case .sleepScore: sleepScores[day]?.value.map(Double.init)
        case .sleep: nights[day]?.minutesAsleep.map { kind.kept(Double($0)) }
        case .hrv: nights[day]?.rmssd
        // The strap remembers its own much longer than the nights the other one is worked out from.
        case .restingHeartRate: nights[day]?.restingHeartRate ?? summaries[.restingHeartRate]?[day]?.average
        case .skinTemperature: nights[day]?.skinTemperature
        case .respiration: nights[day]?.breathingRate
        case .spo2: nights[day]?.bloodOxygen
        case .heartRate: summaries[.heartRate]?[day]?.average
        case .stress: summaries[.stress]?[day]?.average
        case .steps: stepsFromZepp(on: day) ?? summaries[.steps]?[day]?.sum
        case .load: loads[day]?.total
        case .form: forms[day]
        }
    }

    /// The norm the other screens show today: for measures of the night the one recovery compares with.
    func norm(of kind: TrendKind, today: DayNumber) -> ClosedRange<Double>? {
        let norm: PersonalNorm?
        switch kind {
        case .form: norm = nil
        case .hrv, .restingHeartRate, .skinTemperature, .respiration, .spo2:
            norm = kind.measure.flatMap { NightNorms(before: today, among: usualNights)[$0] }
        case .sleep:
            let recent = usualNights.filter { $0.day < today && $0.day >= today - Baseline.nights }
            norm = PersonalNorm(
                recent.compactMap(\.minutesAsleep).map { kind.kept(Double($0)) }, minimumSpread: kind.minimumSpread)
        case .heartRate, .stress, .steps:
            let days = metric(of: kind).flatMap { summaries[$0] } ?? [:]
            let recent = TodayDay.worn(
                days.filter { $0.key < today && $0.key >= today - Baseline.nights }.map(\.value))
            norm = PersonalNorm(
                recent.map { kind == .steps ? $0.sum : $0.average }, minimumSpread: kind.minimumSpread)
        case .recovery, .readiness, .energy, .sleepScore, .load:
            let recent = (1...Baseline.nights).compactMap { back in
                day(today - back, noon: .distantPast, of: kind, today: today).fullValue
            }
            norm = PersonalNorm(recent, minimumSpread: kind.minimumSpread)
        }
        // More than 100% cannot be measured.
        return norm.flatMap { $0.range.lowerBound <= kind.limits.upperBound ? $0.range.clamped(to: kind.limits) : nil }
    }
}

/// Days of the calendar and moments in time, also across a clock change.
struct DayClock: Sendable {
    private let calendar: Calendar

    init(timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    func day(of date: Date) -> DayNumber {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return DayNumber(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    func start(of day: DayNumber) -> Date { calendar.startOfDay(for: noon(of: day)) }

    func noon(of day: DayNumber) -> Date {
        let day = CalendarDay(day)
        let parts = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        return calendar.date(from: parts) ?? .distantPast
    }
}
