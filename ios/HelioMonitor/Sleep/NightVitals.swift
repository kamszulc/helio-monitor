import Foundation
import HelioAnalytics
import HelioLanguage

/// What was usual in the nights before one day.
struct NightNorms {
    private let norms: [Measure: PersonalNorm]

    /// - Parameter nights: One per day. Leave out those that should not shape the norm.
    init(before day: DayNumber, among nights: [Night]) {
        var norms: [Measure: PersonalNorm] = [:]
        for measure in NightVitals.measures {
            guard let signal = measure.nightSignal, let baseline = Baseline(of: signal, before: day, in: nights)
            else { continue }
            // HRV is compared on a logarithmic scale.
            norms[measure] = measure == .hrv ? PersonalNorm(baseline, unit: exp) : PersonalNorm(baseline)
        }
        self.norms = norms
    }

    /// Nil with too few nights.
    subscript(measure: Measure) -> PersonalNorm? { norms[measure] }
}

/// What the body did during one night, against the user's own norm.
struct NightVitals {
    static let measures: [Measure] = [.restingHeartRate, .hrv, .spo2, .respiration, .skinTemperature]

    let night: Night
    let norms: NightNorms

    init(_ night: Night, norms: NightNorms) {
        self.night = night
        self.norms = norms
    }

    init(_ night: Night, among nights: [Night]) {
        self.init(night, norms: NightNorms(before: night.day, among: nights))
    }

    /// Nil when the night has no such measurement.
    func reading(_ measure: Measure) -> MeasureReading? {
        guard let value = measure.nightValue(night) else { return nil }
        guard measure.isComparable(night) else {
            return measure.reading(value, note: localized(.Sleep.vitalsNotComparable))
        }
        let norm = norms[measure]?.range
        return measure.reading(
            value, norm: norm, note: norm == nil ? localized(.Today.normAfterNights(count: Baseline.minimumCount)) : nil
        )
    }

    func rangeText(_ measure: Measure) -> String? { norms[measure].map { measure.text($0.range) } }

    /// Why HRV and heart rate are shown without the norm. Nil when they are compared.
    var note: String? {
        guard !night.isValid else { return nil }
        let reasons = Night.Shortfall.allCases.filter(night.shortfalls.contains).map { shortfall in
            switch shortfall {
            case .sleep: localized(.Sleep.vitalsShortfallSleep)
            case .rmssd: localized(.Sleep.vitalsShortfallHrv)
            case .heartRate: localized(.Sleep.vitalsShortfallHeartRate)
            }
        }
        return localized(.Sleep.vitalsNote(reasons: reasons.joined(separator: ", ")))
    }
}

extension Measure {
    /// The number of the whole night, in the unit of the measure.
    func nightValue(_ night: Night) -> Double? {
        switch self {
        case .restingHeartRate: night.restingHeartRate
        case .hrv: night.rmssd
        case .spo2: night.bloodOxygen
        case .respiration: night.breathingRate
        case .skinTemperature: night.skinTemperature
        default: nil
        }
    }

    /// HRV and heart rate of a night with too little data are shown, but not compared.
    func isComparable(_ night: Night) -> Bool { nightSignal?.value(of: night) != nil }

    fileprivate var nightSignal: NightSignal? {
        switch self {
        case .restingHeartRate: .restingHeartRate
        case .hrv: .hrv
        case .spo2: .bloodOxygen
        case .respiration: .breathingRate
        case .skinTemperature: .skinTemperature
        default: nil
        }
    }
}
