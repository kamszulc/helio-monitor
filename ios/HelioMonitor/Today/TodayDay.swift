import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// Everything "Dziś" shows about one day, today or an earlier one.
struct TodayDay: Equatable {
    struct Chart: Equatable {
        let points: [TrendPoint]
        let norm: ClosedRange<Double>?
    }

    static let chartDays = 30
    static let earlierMornings = 6
    /// Without it a very steady history would make every small change stand out.
    static let minimumSpreads: [Measure: Double] = [.sleep: 15, .stress: 3, .steps: 250]

    let day: CalendarDay
    let today: CalendarDay
    /// Nil when nothing is known about the day.
    let recovery: Recovery?
    let state: RecoveryState
    /// Scores of the mornings before, oldest first.
    let mornings: [Int?]
    /// A measure without a value is not here.
    private(set) var readings: [Measure: MeasureReading] = [:]
    /// The norm in words, where there is one.
    private(set) var norms: [Measure: String] = [:]
    private(set) var charts: [Measure: Chart] = [:]
    let hasEarlier: Bool
    /// The scores worked out next to recovery; `load` adds them.
    var indicators = TodayIndicators()

    var isToday: Bool { day == today }

    /// The day `days` later. Nil for today, which is followed past midnight.
    func neighbour(_ days: Int) -> CalendarDay? {
        let other = CalendarDay(DayNumber(day) + days)
        return other < today ? other : nil
    }

    /// - Parameter day: Nil for today.
    @concurrent static func load(
        _ day: CalendarDay? = nil, from database: HelioDatabase, now: Date, timeZone: TimeZone = .current
    ) async throws -> TodayDay {
        let today = CalendarDay(epochSeconds: Int(now.timeIntervalSince1970), timeZone: timeZone)
        let day = min(day ?? today, today)
        let first = CalendarDay(DayNumber(day) - Baseline.nights)
        async let recoveries = database.recoveries(in: first...day)
        async let nights = database.nights(in: first...day)
        async let lastSync = database.lastCompleteSync()
        let isSyncedToday =
            try await lastSync.map {
                CalendarDay(epochSeconds: Int($0.timeIntervalSince1970), timeZone: timeZone) == today
            } ?? false
        var result = TodayDay(
            day: day, today: today, recoveries: try await recoveries, nights: try await nights,
            isWaitingForNight: day == today && !isSyncedToday, timeZone: timeZone)
        try await result.addTotals(.stress, .stress, from: database, timeZone: timeZone) { $0.average }
        try await result.addTotals(.steps, .steps, from: database, timeZone: timeZone) { $0.sum }
        result.indicators = try await TodayIndicators.load(
            day, chart: chartDays(until: day, timeZone: timeZone), from: database)
        return result
    }

    /// Without stress and steps, which `load` adds.
    init(
        day: CalendarDay, today: CalendarDay, recoveries: [CalendarDay: Recovery], nights: [CalendarDay: Night],
        isWaitingForNight: Bool, timeZone: TimeZone
    ) {
        self.day = day
        self.today = today
        let number = DayNumber(day)
        recovery = recoveries[day]
        state = RecoveryState(recoveries[day], night: nights[day], isWaitingForNight: isWaitingForNight)
        mornings = (1...Self.earlierMornings).reversed().map { recoveries[CalendarDay(number - $0)]?.score }
        // Every day since the first data has a result.
        hasEarlier = recoveries[CalendarDay(number - 1)] != nil

        let usualNights = nights.usual(recoveries)
        let night = nights[day]
        let days = Self.chartDays(until: day, timeZone: timeZone)

        func chart(_ norm: ClosedRange<Double>?, _ value: (Night) -> Double?) -> Chart {
            Chart(points: days.map { TrendPoint(date: $0.noon, value: nights[$0.day].flatMap(value)) }, norm: norm)
        }
        let vitals = NightNorms(before: number, among: usualNights)
        for measure in NightVitals.measures {
            let norm = vitals[measure]
            norms[measure] = norm.map { localized(.Today.normUsual(range: measure.text($0.range))) }
            charts[measure] = chart(norm?.range) { measure.isComparable($0) ? measure.nightValue($0) : nil }
            readings[measure] = night.flatMap { NightVitals($0, norms: vitals).reading(measure) }
        }
        // The temperature alone says little, so it is shown as a change.
        if let norm = vitals[.skinTemperature] {
            let spread = norm.range.upperBound - norm.center
            charts[.skinTemperature] = chart(-spread...spread) { $0.skinTemperature.map { $0 - norm.center } }
            readings[.skinTemperature] = night?.skinTemperature.map {
                .skinTemperatureChange($0 - norm.center, spread: spread)
            }
        }

        let norm = PersonalNorm.sleep(before: number, among: usualNights)
        norms[.sleep] = norm.map { localized(.Today.normUsual(range: Measure.sleep.text($0.range))) }
        charts[.sleep] = chart(norm.map { $0.range.lowerBound / 60...$0.range.upperBound / 60 }) {
            $0.minutesAsleep.map { Double($0) / 60 }
        }
        readings[.sleep] = night?.minutesAsleep.map {
            Measure.sleep.reading(
                Double($0), norm: norm?.range,
                note: norm == nil ? localized(.Today.normAfterNights(count: Baseline.minimumCount)) : nil)
        }
    }

    /// Stress and steps change until midnight, so a day that is not over is compared with the same part of the
    /// earlier ones.
    private mutating func addTotals(
        _ measure: Measure, _ metric: Metric, from database: HelioDatabase, timeZone: TimeZone,
        value: (DailySummary) -> Double
    ) async throws {
        let days = CalendarDay(DayNumber(day) - Baseline.nights)...day
        let spread = Self.minimumSpreads[measure] ?? 0
        let latest =
            measure == .steps
            ? try await database.latest(.activity)?.time : try await database.latest(.stress)?.time
        let end = latest.flatMap { Self.secondOfDay(after: $0, on: day, timeZone: timeZone) }
        let whole = try await database.dailySummaries(of: metric, in: days)
        var part = whole
        if let end { part = try await database.dailySummaries(of: metric, in: days, before: end) }

        let past = Self.worn(part.filter { $0.day < day })
        let norm = PersonalNorm(past.map(value), minimumSpread: spread)
        let time = end.map { Wording.time(secondOfDay: $0) }
        let until = time.map { localized(.Today.normUntil(time: $0)) }
        norms[measure] = norm.map {
            let range = measure.text($0.range)
            return localized(
                time.map { .Today.normUsualUntil(range: range, time: $0) } ?? .Today.normUsual(range: range))
        }
        if let shown = part.first(where: { $0.day == day }) {
            let isWorn = Self.worn(past + [shown]).contains(shown)
            let judged = measure.reading(value(shown), norm: isWorn ? norm?.range : nil)
            let status =
                isWorn
                ? judged.norm?.status.label ?? localized(.Today.normAfterDays(count: Baseline.minimumCount))
                : localized(.Today.normPartialDay)
            readings[measure] = MeasureReading(
                parts: judged.parts, spoken: judged.spoken, norm: judged.norm,
                note: [until, status].compactMap(\.self).joined(separator: ", "))
        }

        // A day that is not over would look like a sudden drop.
        let finished = Self.worn(whole.filter { end == nil || $0.day < day })
        let values = Dictionary(uniqueKeysWithValues: finished.map { ($0.day, value($0)) })
        charts[measure] = Chart(
            points: Self.chartDays(until: day, timeZone: timeZone).map {
                TrendPoint(date: $0.noon, value: values[$0.day])
            },
            norm: PersonalNorm(finished.filter { $0.day < day }.map(value), minimumSpread: spread)?.range)
    }

    /// Leaves out days with less than half of the measurements of the fullest one: the strap was mostly off.
    static func worn(_ days: [DailySummary]) -> [DailySummary] {
        let most = days.map(\.count).max() ?? 0
        return days.filter { $0.count * 2 >= most }
    }

    /// When the measurements of `day` end. Nil when the newest one, `time`, is of another day.
    static func secondOfDay(after time: Int, on day: CalendarDay, timeZone: TimeZone) -> Int? {
        guard CalendarDay(epochSeconds: time, timeZone: timeZone) == day else { return nil }
        let offset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(time)))
        return ((time + offset) % 86_400 / 60 + 1) * 60
    }

    static func chartDays(until day: CalendarDay, timeZone: TimeZone) -> [(day: CalendarDay, noon: Date)] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return (0..<chartDays).reversed().map { back in
            let day = CalendarDay(DayNumber(day) - back)
            let parts = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
            return (day, calendar.date(from: parts) ?? .distantPast)
        }
    }
}

extension TodayDay {
    /// "Dziś", "Wczoraj", "Sob., 20 gru".
    var title: String {
        switch DayNumber(today).rawValue - DayNumber(day).rawValue {
        case 0: return localized(.Today.dayToday)
        case 1: return localized(.Today.dayYesterday)
        default:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let date = Date(timeIntervalSince1970: TimeInterval(DayNumber(day).rawValue) * 86_400)
            let style = Date.FormatStyle(locale: Wording.locale, calendar: calendar, timeZone: .gmt)
            let text = date.formatted(style.weekday(.abbreviated).day().month(.abbreviated))
            return text.prefix(1).uppercased() + text.dropFirst()
        }
    }
}
