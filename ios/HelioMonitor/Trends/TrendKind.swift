import Foundation
import HelioAnalytics
import HelioLanguage
import HelioStore

/// What the trends are about: every measure with one value per day, and the training load, which is no `Measure`.
/// Raw values: `-miara hrv` opens its chart (screenshots).
enum TrendKind: String, CaseIterable, Identifiable, Hashable {
    case recovery = "regeneracja"
    case readiness = "gotowosc"
    case energy = "energia"
    case sleepScore = "ocena-snu"
    case sleep = "sen"
    case hrv = "hrv"
    case restingHeartRate = "tetno-spoczynkowe"
    case skinTemperature = "temperatura"
    case respiration = "oddech"
    case spo2 = "spo2"
    case heartRate = "tetno"
    case stress = "stres"
    case steps = "kroki"
    case load = "obciazenie"
    case form = "forma"

    enum Group: CaseIterable, Identifiable {
        case night, day, training

        var id: Self { self }
        var title: String {
            switch self {
            case .night: localized(.Trends.groupNight)
            case .day: localized(.Trends.groupDay)
            case .training: localized(.Trends.groupTraining)
            }
        }
        var kinds: [TrendKind] { TrendKind.allCases.filter { $0.group == self } }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .recovery, .readiness, .energy, .sleepScore, .sleep, .hrv, .restingHeartRate, .skinTemperature,
            .respiration,
            .spo2:
            .night
        case .heartRate, .stress, .steps: .day
        case .load, .form: .training
        }
    }

    /// Nil for a measure of the app's own scores.
    var indicator: Indicator? {
        switch self {
        case .readiness: .readiness
        case .energy: .energy
        case .sleepScore: .sleepScore
        default: nil
        }
    }

    /// Nil for the training load and the scores.
    var measure: Measure? {
        switch self {
        case .recovery: .recovery
        case .sleep: .sleep
        case .hrv: .hrv
        case .restingHeartRate: .restingHeartRate
        case .skinTemperature: .skinTemperature
        case .respiration: .respiration
        case .spo2: .spo2
        case .heartRate: .liveHeartRate
        case .stress: .stress
        case .steps: .steps
        case .readiness, .energy, .sleepScore, .load, .form: nil
        }
    }

    var title: String {
        switch self {
        case .heartRate: localized(.Trends.kindHeartRate)
        case .load: localized(.Trends.kindLoad)
        case .form: localized(.Trends.kindForm)
        case .energy: localized(.Trends.kindEnergy)
        default: indicator?.title ?? measure?.title ?? ""
        }
    }

    var symbol: String {
        switch self {
        case .load: "figure.strengthtraining.traditional"
        case .form: "scalemass"
        default: indicator?.symbol ?? measure?.symbol ?? ""
        }
    }

    /// Load and form come from workouts, so they take the colour of a workout.
    var tint: ColorToken { indicator?.tint ?? measure?.tint ?? DS.Palette.workout }

    /// Totals of a day are bars from 0, everything else is a line.
    var isTotal: Bool { self == .steps || self == .load }

    /// Written with "%": the scores of 0-100, stress and blood oxygen.
    var isPercent: Bool { isScore || self == .stress || self == .spo2 }

    /// A score of the app, shown on the whole scale of 0-100%.
    var isScore: Bool {
        switch self {
        case .recovery, .readiness, .energy, .sleepScore: true
        default: false
        }
    }

    /// The unit of the axis, when its numbers do not say it themselves.
    var axisUnit: String? {
        switch self {
        case .sleep: localized(.Common.unitHours)
        case .steps: localized(.Common.unitSteps)
        case .load, .form: "TRIMP"
        default: isPercent ? nil : measure?.unit
        }
    }

    /// What one day stands for, under the chart.
    var explanation: String {
        switch self {
        case .recovery: localized(.Trends.explanationRecovery)
        case .readiness: localized(.Trends.explanationReadiness)
        case .energy: localized(.Trends.explanationEnergy)
        case .sleepScore: localized(.Trends.explanationSleepScore)
        case .sleep: localized(.Trends.explanationSleep)
        case .hrv: localized(.Trends.explanationHrv)
        case .restingHeartRate: localized(.Trends.explanationRestingHeartRate)
        case .skinTemperature: localized(.Trends.explanationSkinTemperature)
        case .respiration: localized(.Trends.explanationRespiration)
        case .spo2: localized(.Trends.explanationSpo2)
        case .heartRate: localized(.Trends.explanationHeartRate)
        case .stress: localized(.Trends.explanationStress)
        case .steps: localized(.Trends.explanationSteps)
        case .load: localized(.Trends.explanationLoad)
        case .form: localized(.Trends.explanationForm)
        }
    }

    // MARK: - Numbers

    /// Never less than this, so that a very steady history cannot make a tiny change look big. Measures of the night
    /// have theirs in `NightSignal`.
    var minimumSpread: Double {
        switch self {
        case .recovery, .readiness, .energy, .sleepScore: 3
        case .heartRate: 2
        case .load: 5
        case .sleep, .stress, .steps: measure.flatMap { TodayDay.minimumSpreads[$0] }.map(kept) ?? 0
        case .hrv, .restingHeartRate, .skinTemperature, .respiration, .spo2, .form: 0
        }
    }

    /// Values that can exist at all.
    var limits: ClosedRange<Double> {
        switch self {
        case .recovery, .readiness, .energy, .sleepScore, .stress, .spo2: 0...100
        case .form: -.greatestFiniteMagnitude ... .greatestFiniteMagnitude
        default: 0 ... .greatestFiniteMagnitude
        }
    }

    /// Sleep is measured in minutes and kept in hours here, so the axis has round hours.
    func kept(_ value: Double) -> Double { self == .sleep ? value / 60 : value }
    private func measured(_ value: Double) -> Double { self == .sleep ? value * 60 : value }
    private func measured(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        measured(range.lowerBound)...measured(range.upperBound)
    }

    func reading(_ value: Double, norm: ClosedRange<Double>? = nil) -> MeasureReading {
        if let measure { return measure.reading(measured(value), norm: norm.map(measured)) }
        let whole = value.rounded()
        let against = norm.map { NormReading(value: whole, range: $0.lowerBound.rounded()...$0.upperBound.rounded()) }
        if isPercent { return .percent(Int(whole), norm: against) }
        return MeasureReading(
            points(value), "", spoken: whole < 0 ? "minus \(Int(-whole))" : "\(Int(whole))", norm: against)
    }

    /// "48 ms", "7 h 42 min".
    func text(_ value: Double) -> String { measure?.text(measured(value)) ?? points(value) }

    /// "41–55 ms".
    func text(_ range: ClosedRange<Double>) -> String {
        if let measure { return measure.text(measured(range)) }
        // "55–70%", the sign once.
        let low = isPercent ? "\(Int(range.lowerBound.rounded()))" : points(range.lowerBound)
        return "\(low)–\(points(range.upperBound))"
    }

    /// Load and form have no unit; only form can be on both sides of 0.
    private func points(_ value: Double) -> String {
        let whole = Int(value.rounded())
        if isPercent { return Wording.percent(whole) }
        let size = abs(whole).formatted(.number.locale(Wording.locale))
        return whole < 0 ? "−\(size)" : self == .form && whole > 0 ? "+\(size)" : size
    }

    // MARK: - Export

    /// Column of the table with daily values.
    var column: String {
        switch self {
        case .recovery: localized(.Trends.columnRecovery)
        case .readiness: localized(.Trends.columnReadiness)
        case .energy: localized(.Trends.columnEnergy)
        case .sleepScore: localized(.Trends.columnSleepScore)
        case .sleep: localized(.Trends.columnSleep)
        case .hrv: localized(.Trends.columnHrv)
        case .restingHeartRate: localized(.Trends.columnRestingHeartRate)
        case .skinTemperature: localized(.Trends.columnSkinTemperature)
        case .respiration: localized(.Trends.columnRespiration)
        case .spo2: localized(.Trends.columnSpo2)
        case .heartRate: localized(.Trends.columnHeartRate)
        case .stress: localized(.Trends.columnStress)
        case .steps: Measure.steps.title
        case .load: localized(.Trends.columnLoad)
        case .form: localized(.Trends.columnForm)
        }
    }

    func exported(_ value: Double) -> Double {
        self == .sleep ? measured(value).rounded() : (value * 100).rounded() / 100
    }

    /// The raw measurements behind it.
    var tables: [CSVTable] {
        switch self {
        case .recovery, .readiness, .energy, .form: []
        case .sleep, .sleepScore: [.sleep, .sleepStages]
        case .hrv: [.hrvRMSSD, .hrvSDNN]
        case .restingHeartRate: [.minutes, .restingHeartRate, .restingHeartRateRealtime]
        case .skinTemperature: [.skinTemperature]
        case .respiration: [.breathRate]
        case .spo2: [.sleepSpO2, .spo2]
        case .heartRate: [.minutes, .heartRate, .dailyMaxHeartRate]
        case .stress: [.stress]
        case .steps: [.minutes, .minuteDetails]
        case .load: [.minutes, .workouts, .workoutHeartRate, .phoneWorkouts, .phoneWorkoutHeartRate, .pai]
        }
    }
}
