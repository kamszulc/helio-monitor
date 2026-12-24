import Foundation
import HelioAnalytics
import HelioLanguage
import HelioStore

/// The profile as typed. Every field may stay empty.
struct ProfileDraft: Equatable {
    enum Field: CaseIterable, Hashable {
        case birthYear, height, weight, maximumHeartRate
    }

    var sex: UserProfile.Sex?
    private var texts: [Field: String] = [:]
    private let currentYear: Int
    /// What is not on the form stays as it was.
    private let original: UserProfile

    init(_ profile: UserProfile? = nil, now: Date = .now) {
        original = profile ?? UserProfile()
        currentYear = Calendar(identifier: .gregorian).component(.year, from: now)
        sex = original.sex
        texts[.birthYear] = original.birthYear.map(String.init)
        texts[.height] = original.heightCentimetres.map(Self.text)
        texts[.weight] = original.weightKilograms.map(Self.text)
        texts[.maximumHeartRate] = original.maximumHeartRate.map(String.init)
    }

    subscript(field: Field) -> String {
        get { texts[field] ?? "" }
        set { texts[field] = newValue }
    }

    private func range(of field: Field) -> ClosedRange<Double> {
        switch field {
        case .birthYear: Double(currentYear - 100)...Double(currentYear - 10)
        case .height: 100...230
        case .weight: 30...250
        case .maximumHeartRate:
            Double(MaximumHeartRate.Rules.tested.lowerBound)...Double(MaximumHeartRate.Rules.tested.upperBound)
        }
    }

    /// Nil when the field is empty or right.
    func error(in field: Field) -> String? {
        guard !self[field].allSatisfy(\.isWhitespace), value(of: field) == nil else { return nil }
        let range = range(of: field)
        return localized(.Profile.errorRange(low: Int(range.lowerBound), high: Int(range.upperBound)))
    }

    /// Nil while any field is wrong.
    var profile: UserProfile? {
        guard Field.allCases.allSatisfy({ error(in: $0) == nil }) else { return nil }
        var profile = original
        profile.birthYear = value(of: .birthYear).map { Int($0) }
        profile.sex = sex
        profile.heightCentimetres = value(of: .height)
        profile.weightKilograms = value(of: .weight)
        profile.maximumHeartRate = value(of: .maximumHeartRate).map { Int($0) }
        return profile
    }

    private func value(of field: Field) -> Double? {
        let text = self[field].filter { !$0.isWhitespace }.replacing(",", with: ".")
        guard let value = Double(text), range(of: field).contains(value) else { return nil }
        let isWhole = field == .birthYear || field == .maximumHeartRate
        return isWhole && value != value.rounded() ? nil : value
    }

    private static func text(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(Wording.locale))
    }
}
