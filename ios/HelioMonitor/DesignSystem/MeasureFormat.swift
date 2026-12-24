import Foundation
import HelioLanguage

/// How each measure is written and read aloud. Values come in the units they are measured in: minutes for sleep,
/// ms, beats and breaths per minute, percent, °C and steps.
extension Measure {
    /// The value as precise as it is shown, so "in the norm" is decided by the numbers the user sees.
    func rounded(_ value: Double) -> Double {
        switch self {
        case .skinTemperature, .respiration: (value * 10).rounded() / 10
        default: value.rounded()
        }
    }

    var unit: String {
        switch self {
        case .hrv: "ms"
        case .restingHeartRate, .liveHeartRate: localized(.Common.unitBeatsPerMinute)
        case .recovery, .stress, .spo2: "%"
        case .skinTemperature: "°C"
        case .respiration: "/min"
        case .sleep, .steps: ""
        }
    }

    func reading(_ value: Double, norm: ClosedRange<Double>? = nil, note: String? = nil) -> MeasureReading {
        MeasureReading(
            parts: parts(value), spoken: spoken(value),
            norm: norm.map {
                NormReading(value: rounded(value), range: rounded($0.lowerBound)...rounded($0.upperBound))
            }, note: note)
    }

    /// "7 h 42 min", "58 ms".
    func text(_ value: Double) -> String {
        parts(value).map { $0.unit.isEmpty ? $0.number : "\($0.number)\($0.unit == "%" ? "" : " ")\($0.unit)" }
            .joined(separator: " ")
    }

    /// "41–55 ms", "od 7 h 10 min do 8 h".
    func text(_ range: ClosedRange<Double>) -> String {
        let (low, high) = (rounded(range.lowerBound), rounded(range.upperBound))
        if low == high { return text(low) }
        if self == .sleep { return localized(.Common.rangeWords(low: text(low), high: text(high))) }
        let unit = unit.isEmpty || unit == "%" ? unit : " \(unit)"
        return "\(number(low))–\(number(high))\(unit)"
    }

    private func parts(_ value: Double) -> [MeasureReading.Part] {
        guard self == .sleep else { return [.init(number: number(value), unit: unit)] }
        return SleepText.duration(Int(value.rounded())).parts
    }

    private func number(_ value: Double) -> String {
        switch self {
        case .skinTemperature, .respiration: Wording.decimal(value)
        default: Wording.whole(Int(value.rounded()))
        }
    }

    private func spoken(_ value: Double) -> String {
        let whole = Int(value.rounded())
        switch self {
        case .sleep: return SleepText.duration(whole).spoken
        case .hrv: return localized(.Common.spokenMilliseconds(count: whole))
        case .restingHeartRate, .liveHeartRate:
            return localized(.Common.spokenBeatsPerMinute(count: whole))
        case .spo2: return localized(.Common.spokenPercent(count: whole))
        case .skinTemperature: return localized(.Common.spokenCelsius(value: number(value)))
        case .respiration: return localized(.Common.spokenBreaths(value: number(value)))
        case .steps: return localized(.Common.spokenSteps(count: whole))
        case .recovery, .stress: return Wording.spoken(Wording.percent(whole))
        }
    }
}

extension MeasureReading {
    /// Skin temperature against the usual one: "+0,1 °C". The value alone says little.
    static func skinTemperatureChange(_ change: Double, spread: Double) -> MeasureReading {
        let measure = Measure.skinTemperature
        let change = measure.rounded(change)
        let size = Wording.decimal(abs(change))
        let spoken =
            change == 0
            ? localized(.Common.skinTemperatureSame)
            : localized(
                change > 0
                    ? .Common.skinTemperatureHigher(size: size) : .Common.skinTemperatureLower(size: size))
        return MeasureReading(
            // "0,0 °C" would read as a temperature; the sign says that it is a difference.
            change == 0 ? "±\(size)" : Wording.signed(change), measure.unit, spoken: spoken,
            norm: NormReading(value: change, range: -measure.rounded(spread)...measure.rounded(spread)))
    }
}

extension MeasureReading {
    /// A score of 0-100: "62%", read aloud as "62 percent".
    static func percent(_ value: Int, norm: NormReading? = nil) -> MeasureReading {
        MeasureReading("\(value)", "%", spoken: Wording.spoken(Wording.percent(value)), norm: norm)
    }
}
