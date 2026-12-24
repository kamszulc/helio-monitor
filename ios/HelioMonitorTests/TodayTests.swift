import Foundation
import HelioAnalytics
import HelioDemo
import HelioProtocol
import HelioStore
import HelioSync
import Testing

@testable import HelioMonitor

/// What "Dziś" says about each sample scenario, and that a missing measurement never becomes a number.
@Suite(.timeLimit(.minutes(1))) struct TodayTests {
    /// 2026-12-10, 9:41 in Warsaw.
    private static let now = Date(timeIntervalSince1970: 1_796_892_060)
    private static let warsaw = TimeZone(identifier: "Europe/Warsaw") ?? .gmt
    private static let nightly: [Measure] = [
        .sleep, .hrv, .restingHeartRate, .spo2, .skinTemperature, .respiration,
    ]
    private static let all = nightly + [.stress, .steps]

    private func database(_ scenario: DemoScenario) async throws -> HelioDatabase {
        try await DemoData(scenario, now: Self.now, timeZone: Self.warsaw).makeDatabase()
    }

    private func today(_ scenario: DemoScenario) async throws -> TodayDay {
        try await TodayDay.load(from: database(scenario), now: Self.now, timeZone: Self.warsaw)
    }

    @Test(.language(.polish)) func goodNight() async throws {
        let day = try await today(.goodNight)
        guard case .score(let score, let verdict, let reason) = day.state else {
            Issue.record("no score")
            return
        }
        #expect(score >= Recovery.Verdicts.better)
        #expect(verdict == "Lepiej niż zwykle")
        #expect(reason == day.recovery?.sentence)
        #expect(day.title == "Dziś")
        #expect(day.hasEarlier)
        #expect(day.mornings.count == 6)
        for measure in Self.all {
            #expect(day.readings[measure]?.norm != nil, "\(measure)")
            #expect(day.norms[measure]?.hasPrefix("zwykle ") == true, "\(measure)")
            #expect(day.charts[measure]?.points.count == 30, "\(measure)")
            #expect(day.charts[measure]?.norm != nil, "\(measure)")
        }
        #expect(day.readings[.hrv]?.norm?.status == .above)
        #expect(day.readings[.restingHeartRate]?.norm?.status == .below)
        // Compared with the same part of the earlier days, and not drawn as a drop.
        #expect(day.readings[.steps]?.footnote?.hasPrefix("do 9:35, ") == true)
        #expect(day.charts[.steps]?.points.last?.value == nil)
        #expect(day.charts[.hrv]?.points.last?.value != nil)
    }

    @Test func theNormIsTheOneRecoveryUses() async throws {
        let day = try await today(.goodNight)
        let pairs: [(Measure, Recovery.Contributor.Kind)] = [
            (.restingHeartRate, .restingHeartRate), (.respiration, .breathingRate), (.spo2, .bloodOxygen),
        ]
        for (measure, kind) in pairs {
            let norm = try #require(day.charts[measure]?.norm)
            let usual = try #require(day.recovery?.contributor(kind)?.usual)
            #expect(abs((norm.lowerBound + norm.upperBound) / 2 - usual) < 0.001, "\(measure)")
        }
        let hrv = try #require(day.charts[.hrv]?.norm)
        #expect(hrv.contains(try #require(day.recovery?.contributor(.hrv)?.usual)))
    }

    @Test func weakNight() async throws {
        let day = try await today(.weakNight)
        #expect(try #require(day.state.score) < Recovery.Verdicts.weaker)
        #expect(day.readings[.sleep]?.norm?.status == .below)
        #expect(day.readings[.hrv]?.norm?.status == .below)
        #expect(day.readings[.restingHeartRate]?.norm?.status == .above)
        #expect(day.readings[.skinTemperature]?.parts.first?.number.hasPrefix("+") == true)
        #expect(day.recovery?.calculation != nil)
    }

    @Test func firstDay() async throws {
        let day = try await today(.firstDay)
        #expect(day.state == .learning(nights: 0, needed: 7))
        #expect(!day.hasEarlier)
        for measure in Self.nightly {
            #expect(day.readings[measure] == nil, "\(measure)")
            #expect(day.norms[measure] == nil, "\(measure)")
        }
    }

    @Test(.language(.polish)) func fiveNights() async throws {
        let day = try await today(.fiveNights)
        #expect(day.state == .learning(nights: 5, needed: 7))
        #expect(day.readings[.hrv]?.footnote == "norma po 7 nocach")
        #expect(day.readings[.steps]?.footnote == "do 9:35, norma po 7 dniach")
        // Nothing to compare it with yet, so the temperature itself.
        #expect(day.readings[.skinTemperature]?.parts.first?.number.hasPrefix("3") == true)
    }

    @Test(.language(.polish)) func missingMeasurementsKeepTheirNorm() async throws {
        let day = try await today(.missingData)
        #expect(day.state == .missing(reason: "Brak wyniku, bo z tej nocy jest za mało danych: HRV."))
        for measure in [Measure.hrv, .skinTemperature, .spo2] {
            #expect(day.readings[measure] == nil, "\(measure)")
            #expect(day.norms[measure] != nil, "\(measure)")
            #expect(day.charts[measure]?.points.last?.value == nil, "\(measure)")
        }
        #expect(day.readings[.restingHeartRate]?.footnote == "bez porównania")
        #expect(day.readings[.restingHeartRate]?.norm == nil)
        #expect(day.readings[.sleep]?.norm != nil)
    }

    @Test(.language(.polish)) func threeDaysWithoutASync() async throws {
        let database = try await database(.staleSync)
        let day = try await TodayDay.load(from: database, now: Self.now, timeZone: Self.warsaw)
        #expect(day.readings.isEmpty)
        guard case .missing(let reason) = day.state else {
            Issue.record("\(day.state)")
            return
        }
        #expect(reason.hasPrefix("Nie ma jeszcze danych z tej nocy."))

        // The last day with data, three days back, ends with the sync.
        let back = CalendarDay(DayNumber(day.today) - 3)
        let last = try await TodayDay.load(back, from: database, now: Self.now, timeZone: Self.warsaw)
        #expect(last.state.score != nil)
        #expect(last.readings[.steps]?.footnote?.hasPrefix("do 21:00") == true)
        #expect(last.title == "Pon., 7 gru")
    }

    @Test(.language(.polish)) func goingThroughTheDays() async throws {
        let database = try await database(.goodNight)
        let today = try await TodayDay.load(from: database, now: Self.now, timeZone: Self.warsaw)
        let previous = try #require(today.neighbour(-1))
        let yesterday = try await TodayDay.load(previous, from: database, now: Self.now, timeZone: Self.warsaw)
        #expect(yesterday.title == "Wczoraj")
        #expect(!yesterday.isToday)
        #expect(yesterday.state.score == today.mornings.last)
        #expect(yesterday.neighbour(1) == nil)
        // A whole day needs no time.
        #expect(yesterday.readings[.steps]?.footnote?.contains("do ") == false)
        #expect(yesterday.charts[.steps]?.points.last?.value != nil)

        // Back to the first day, and never further than today.
        let first = CalendarDay(DayNumber(today.today) - 125)
        #expect(try await !TodayDay.load(first, from: database, now: Self.now, timeZone: Self.warsaw).hasEarlier)
        let tomorrow = CalendarDay(DayNumber(today.today) + 1)
        #expect(try await TodayDay.load(tomorrow, from: database, now: Self.now, timeZone: Self.warsaw).isToday)
    }

    @Test(.language(.polish)) func anEmptyDatabaseHasNoNumbers() async throws {
        let day = try await TodayDay.load(from: HelioDatabase(), now: Self.now, timeZone: Self.warsaw)
        #expect(day.readings.isEmpty)
        #expect(day.norms.isEmpty)
        #expect(!day.hasEarlier)
        #expect(day.state == .missing(reason: "Nie ma danych z tego dnia."))
        #expect(day.charts.values.allSatisfy { $0.points.allSatisfy { $0.value == nil } })
    }

    // MARK: - Recovery in words

    @Test(.language(.polish)) func contributorsSayHowTheyCount() async throws {
        let recovery = try #require(try await today(.goodNight).recovery)
        #expect(recovery.contributors.count == Recovery.Contributor.Kind.allCases.count)
        let hrv = try #require(recovery.contributor(.hrv))
        #expect(hrv.impactText?.hasPrefix("+") == true)
        #expect(hrv.accessibilityText.contains("podnosi wynik o"))
        #expect(hrv.accessibilityText.contains("zwykle"))
        let timing = try #require(recovery.contributor(.lowestHeartRateTiming))
        #expect(timing.impactText == nil)
        #expect(timing.note.hasSuffix("nie zmienia wyniku"))
        #expect(recovery.basis.count >= 3)

        let missing = try #require(try await today(.missingData).recovery)
        let noHRV = try #require(missing.contributor(.hrv))
        #expect(noHRV.valueText == nil)
        #expect(noHRV.impactText == nil)
        #expect(noHRV.note == "Brak pomiaru")
        #expect(noHRV.accessibilityText.hasPrefix("HRV, brak danych, zwykle"))
        #expect(missing.calculation == nil)
        let collecting = try #require(try await today(.fiveNights).recovery)
        #expect(collecting.contributor(.hrv)?.note == "Za mało historii: 4 z 7 nocy")
    }

    /// Goes through the first two weeks: no score, then "uczę się", then a full one.
    @Test(.language(.polish)) func learningIsSaidUntilTheNormIsFull() async throws {
        let database = try await database(.goodNight)
        let today = CalendarDay(epochSeconds: Int(Self.now.timeIntervalSince1970), timeZone: Self.warsaw)
        var phases: [Recovery.Phase] = []
        for back in (100...125).reversed() {
            let day = try await TodayDay.load(
                CalendarDay(DayNumber(today) - back), from: database, now: Self.now, timeZone: Self.warsaw)
            let phase = try #require(day.recovery?.phase)
            if phases.last != phase { phases.append(phase) }
            switch day.state {
            case .score(_, _, let reason): #expect(reason.contains("Uczę się") == (phase == .learning))
            case .learning(let nights, let needed): #expect(nights <= needed)
            case .missing: break
            }
        }
        #expect(phases == [.collecting, .learning, .full])
    }

    @MainActor @Test(.language(.polish)) func verdictsAreRelativeToAUsualNight() {
        #expect(Recovery.verdict(100) == "Lepiej niż zwykle")
        #expect(Recovery.verdict(Recovery.usualScore) == "Jak zwykle")
        #expect(Recovery.verdict(69) == "Słabiej niż zwykle")
        #expect(Recovery.verdict(0) == "Dużo słabiej niż zwykle")
        #expect(RecoveryCard.progress(nights: 7, needed: 7).hasSuffix("po następnej nocy."))
    }

    @MainActor @Test func impactBarStaysInside() {
        #expect(ImpactBar.span(0) == (0.5, 0))
        #expect(ImpactBar.span(-100) == (0, 0.5))
        #expect(ImpactBar.span(7.5) == (0.5, 0.25))
    }

    // MARK: - Numbers and VoiceOver

    @Test(.language(.polish)) func valuesAreWrittenInPolish() {
        #expect(Measure.sleep.text(462) == "7 h 42 min")
        #expect(Measure.sleep.text(480) == "8 h")
        #expect(Measure.sleep.text(25) == "25 min")
        #expect(Measure.sleep.text(430...480) == "od 7 h 10 min do 8 h")
        #expect(Measure.hrv.text(41.2...55.4) == "41–55 ms")
        #expect(Measure.spo2.text(96.6) == "97%")
        #expect(Measure.respiration.text(14.23) == "14,2 /min")
        #expect(Wording.signed(-0.04) == "0,0")
        #expect(Wording.signed(0.25) == "+0,3")
        #expect(Wording.signed(-1.2) == "−1,2")
        #expect(Wording.time(secondOfDay: 9 * 3600 + 5 * 60) == "9:05")
    }

    /// Measure, value, unit and norm, in this order.
    @MainActor @Test(.language(.polish)) func voiceOverReadsTheWholeReading() {
        let hrv = Measure.hrv.reading(62, norm: 41...55)
        #expect(Measure.hrv.accessibilityText(for: hrv) == "HRV, 62 milisekundy, powyżej normy")
        let sleep = Measure.sleep.reading(462, norm: 430...480)
        #expect(Measure.sleep.accessibilityText(for: sleep) == "Sen, 7 godzin 42 minuty, w normie")
        let temperature = MeasureReading.skinTemperatureChange(-0.3, spread: 0.2)
        #expect(
            Measure.skinTemperature.accessibilityText(for: temperature)
                == "Temperatura skóry, o 0,3 stopnia niższa niż zwykle, poniżej normy")
        #expect(
            Measure.hrv.accessibilityText(for: nil, usual: "zwykle 41–55 ms")
                == "HRV, brak danych, zwykle 41 do 55 ms")
        // Decided by what is on the screen: 55.4 is shown as 55.
        #expect(Measure.hrv.reading(55.4, norm: 41...55).norm?.status == .within)
        let card = RecoveryCard(state: .score(78, verdict: "Jak zwykle", reason: "Powód."), history: [])
        #expect(card.accessibilityText == "Regeneracja 78 procent. Jak zwykle. Powód.")
    }

    // MARK: - Fresh data

    @Test func oneNoticeAtATime() {
        let now = Self.now
        func notice(_ problem: StrapProblem? = nil, hours: Double?, isBusy: Bool = false) -> TodayNotice? {
            TodayNotice(
                problem: problem, lastSync: hours.map { now.addingTimeInterval(-$0 * 3600) }, isBusy: isBusy, now: now)
        }
        #expect(notice(hours: 1) == nil)
        #expect(notice(hours: 31) == .stale)
        #expect(notice(hours: nil) == .neverSynced)
        #expect(notice(hours: nil, isBusy: true) == nil)
        #expect(notice(.wrongKey, hours: 31) == .problem(.wrongKey))
    }
}
