import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// The five scores on "Dziś" that are no `Measure`. Raw values: `-wskaznik energia` opens the details (screenshots).
enum Indicator: String, CaseIterable, Identifiable, Hashable {
    case sleepScore = "ocena-snu"
    case readiness = "gotowosc"
    case energy = "energia"
    case loadFocus = "obciazenie"
    case vo2Max = "vo2max"

    static var recoveryVersusReadiness: String { localized(.Today.recoveryVersusReadiness) }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sleepScore: localized(.Today.indicatorSleepScore)
        case .readiness: localized(.Today.indicatorReadiness)
        case .energy: localized(.Today.indicatorEnergy)
        case .loadFocus: localized(.Today.indicatorLoadFocus)
        case .vo2Max: "VO₂max"
        }
    }

    /// The name Zepp or Garmin uses.
    var knownAs: String {
        switch self {
        case .sleepScore: "Sleep Score"
        case .readiness: "Training Readiness"
        case .energy: "Body Battery"
        case .loadFocus: "Load Focus"
        case .vo2Max: "VO₂ Max"
        }
    }

    /// Tells the name others use only when it is another one: in English most are the same.
    var note: String {
        title.caseInsensitiveCompare(knownAs) == .orderedSame
            ? localized(.Today.detailEstimate) : localized(.Today.detailKnownAs(name: knownAs))
    }

    var symbol: String {
        switch self {
        case .sleepScore: "moon.stars.fill"
        case .readiness: "figure.run"
        case .energy: "battery.75percent"
        case .loadFocus: "chart.bar.fill"
        case .vo2Max: "wind"
        }
    }

    var tint: ColorToken {
        switch self {
        case .sleepScore: DS.Palette.sleep
        case .readiness: DS.Palette.readiness
        case .energy: DS.Palette.energy
        case .loadFocus: DS.Palette.workout
        case .vo2Max: DS.Palette.vo2Max
        }
    }
}

/// The results of one day and what the charts of the details show.
struct TodayIndicators: Equatable {
    var sleepScore: SleepScore?
    var readiness: TrainingReadiness?
    var energy: Energy?
    var loadFocus: LoadFocus?
    var vo2Max: VO2Max?
    /// One value per day up to the shown one; the energy is the one after waking.
    var histories: [Indicator: [TrendPoint]] = [:]

    static func load(
        _ day: CalendarDay, chart: [(day: CalendarDay, noon: Date)], from database: HelioDatabase
    ) async throws -> TodayIndicators {
        let range = (chart.first?.day ?? day)...day
        async let sleepScores = database.sleepScores(in: range)
        async let readiness = database.trainingReadiness(in: range)
        async let energies = database.energies(in: range)
        async let loadFocuses = database.loadFocuses(in: range)
        async let vo2 = database.vo2Max(in: range)
        let (scores, ready, energy, focus, fitness) = try await (sleepScores, readiness, energies, loadFocuses, vo2)

        func points(_ value: (CalendarDay) -> Int?) -> [TrendPoint] {
            chart.map { TrendPoint(date: $0.noon, value: value($0.day).map(Double.init)) }
        }
        return TodayIndicators(
            sleepScore: scores[day], readiness: ready[day], energy: energy[day], loadFocus: focus[day],
            vo2Max: fitness[day],
            histories: [
                .sleepScore: points { scores[$0]?.value },
                .readiness: points { ready[$0]?.score },
                .energy: points { energy[$0]?.atWake },
                .vo2Max: points { fitness[$0]?.value },
            ])
    }
}
