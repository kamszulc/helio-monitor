import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// Everything the Sleep tab shows, read in one go.
struct SleepHistory: Sendable {
    let today: CalendarDay
    /// Without holes, oldest first, from the first known sleep to today. Empty without any sleep.
    let days: [CalendarDay]
    /// Minutes of sleep the user should get.
    let need: Int
    private let records: [CalendarDay: SleepRecord]
    private let nights: [CalendarDay: Night]
    private let allNights: [Night]
    /// Those that make the norm.
    private let usualNights: [Night]
    private let naps: [DayNumber: Int]
    private let imported: Set<CalendarDay>

    init(
        today: CalendarDay, records: [SleepRecord], nights: [CalendarDay: Night],
        recoveries: [CalendarDay: Recovery] = [:], profile: UserProfile? = nil,
        imported: Set<CalendarDay> = []
    ) {
        self.today = today
        self.records = Dictionary(records.map { ($0.day, $0) }) { _, last in last }
        self.nights = nights
        self.imported = imported
        allNights = Array(nights.values)
        usualNights = nights.usual(recoveries)
        naps = Dictionary(records.compactMap { record in record.napMinutes.map { (DayNumber(record.day), $0) } }) {
            _, last in last
        }
        need = SleepNeed.minutes(age: profile?.age(in: today.year), chosen: profile?.sleepNeedMinutes)
        let last = DayNumber(today)
        let first = records.filter { $0.mainSleep != nil || !$0.naps.isEmpty }.map { DayNumber($0.day) }.min()
        days =
            first.map { first in
                first <= last ? (first.rawValue...last.rawValue).map { CalendarDay(DayNumber(rawValue: $0)) } : []
            } ?? []
    }

    static func load(from data: AppData, timeZone: TimeZone = .current) async throws -> SleepHistory {
        let today = CalendarDay(epochSeconds: Int(data.now.timeIntervalSince1970), timeZone: timeZone)
        let first = min(try await data.database.firstDataDay() ?? today, today)
        return SleepHistory(
            today: today, records: try await data.database.sleep(in: first...today),
            nights: try await data.database.nights(in: first...today),
            recoveries: try await data.database.recoveries(in: first...today),
            profile: try await data.database.profile(), imported: try await data.database.importedNights())
    }

    /// The newest day with a main sleep.
    var latestNight: CalendarDay? { days.last { records[$0]?.mainSleep != nil } }

    func minutesAsleep(on day: CalendarDay) -> Int? { (nights[day] ?? provisionalNight(on: day))?.minutesAsleep }

    func night(on day: CalendarDay) -> SleepNight {
        let record = records[day]
        let number = DayNumber(day)
        let window = allNights.filter {
            $0.day <= number && $0.day > number - SleepDebt.nights && $0.minutesAsleep != nil
        }
        return SleepNight(
            day: day, today: today, record: record, night: nights[day],
            stages: record?.mainSleep.flatMap { main in
                minutesAsleep(on: day).map { StageBreakdown(main, asleep: $0) }
            },
            usualSleep: PersonalNorm.sleep(before: number, among: usualNights)?.range,
            vitals: nights[day].map { NightVitals($0, among: usualNights) },
            debtMinutes: SleepDebt(on: number, nights: allNights, naps: naps, need: need).map {
                Int($0.minutes.rounded())
            },
            nightsForDebt: window.count, need: need, isImported: imported.contains(day))
    }

    /// The length of a sleep whose measurements were not worked out yet, during the first sync.
    private func provisionalNight(on day: CalendarDay) -> Night? {
        records[day]?.mainSleep.map { Night(NightInput(day: DayNumber(day), sleep: SleepSession($0))) }
    }
}

/// One day of the Sleep tab: the night that ended on it and its naps.
struct SleepNight {
    let day: CalendarDay
    let today: CalendarDay
    /// Nil when the strap said nothing about the day.
    let record: SleepRecord?
    /// Nil without a sleep, or until its results are worked out.
    let night: Night?
    /// Nil when it is not known how long the sleep was.
    let stages: StageBreakdown?
    /// Minutes. Nil with too few nights.
    let usualSleep: ClosedRange<Double>?
    let vitals: NightVitals?
    /// Nil with fewer than `SleepDebt.minimumNights` nights.
    let debtMinutes: Int?
    let nightsForDebt: Int
    let need: Int
    /// From a Zepp export, not from the strap.
    var isImported = false

    var isToday: Bool { day == today }

    var sleep: SleepRecord.MainSleep? { record?.mainSleep }

    /// The strap's own rating. Ours, used in recovery when there is none, is never shown as the strap's.
    var strapScore: Int? { sleep?.score }

    var debtText: String {
        guard let debtMinutes else { return localized(.Common.noData) }
        return debtMinutes == 0 ? localized(.Sleep.debtNothing) : SleepText.shortDuration(debtMinutes)
    }

    var debtNote: String {
        guard debtMinutes != nil else {
            let known = localized(.Common.countNights(count: nightsForDebt))
            return localized(
                .Sleep.debtNeeded(minimum: SleepDebt.minimumNights, window: SleepDebt.nights, known: known))
        }
        return localized(.Sleep.debtNote(window: SleepDebt.nights, need: SleepText.shortDuration(need)))
    }

    var stagesNote: String? {
        guard let stages, !stages.parts.isEmpty else { return nil }
        let length = SleepText.shortDuration(stages.asleep)
        let sum = localized(isImported ? .Sleep.stagesSumZepp(length: length) : .Sleep.stagesSumStrap(length: length))
        if stages.knowsREM { return sum }
        return "\(sum) \(localized(isImported ? .Sleep.stagesNoREMZepp : .Sleep.stagesNoREMStrap))"
    }
}
