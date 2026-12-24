import HelioLanguage
import SwiftUI

/// A formatted value ready to show. A missing measurement is a nil reading, never 0.
struct MeasureReading: Equatable {
    struct Part: Equatable {
        let number: String
        let unit: String
    }

    let parts: [Part]
    var norm: NormReading?
    /// Shown instead of the norm status, e.g. "do 14:20".
    var note: String?
    /// Full words for VoiceOver, e.g. "61 uderzeń na minutę".
    let spoken: String

    init(_ number: String, _ unit: String, spoken: String, norm: NormReading? = nil, note: String? = nil) {
        self.init(parts: [Part(number: number, unit: unit)], spoken: spoken, norm: norm, note: note)
    }

    init(parts: [Part], spoken: String, norm: NormReading? = nil, note: String? = nil) {
        self.parts = parts
        self.spoken = spoken
        self.norm = norm
        self.note = note
    }

    var footnote: String? { note ?? norm?.status.label }
}

/// A value against the user's own usual range.
struct NormReading: Equatable {
    enum Status: Equatable {
        case below, within, above

        var label: String {
            switch self {
            case .below: localized(.Common.normBelow)
            case .within: localized(.Common.normWithin)
            case .above: localized(.Common.normAbove)
            }
        }
    }

    let value: Double
    let range: ClosedRange<Double>

    var status: Status {
        if value < range.lowerBound { return .below }
        return value > range.upperBound ? .above : .within
    }
}

extension Measure {
    /// - Parameter usual: The norm in words, read when there is no value.
    /// - Parameter missing: Read instead of a value; `StrapModel?.missing` knows the word.
    func accessibilityText(
        for reading: MeasureReading?, usual: String? = nil, missing: String = localized(.Common.noDataInline)
    ) -> String {
        guard let reading else {
            return Wording.spoken(["\(title), \(missing)", usual].compactMap(\.self).joined(separator: ", "))
        }
        return Wording.spoken([title, reading.spoken, reading.footnote].compactMap(\.self).joined(separator: ", "))
    }
}
