import Foundation
import HelioAnalytics
import HelioProtocol

/// The user's usual range of one measure: the median of earlier days and one spread to each side, which holds about
/// two of three usual days. The same baseline as in the recovery score.
struct PersonalNorm: Equatable {
    /// How many spreads the norm reaches to each side.
    static let width = 1.0

    let center: Double
    let range: ClosedRange<Double>

    init(_ baseline: Baseline, unit: (Double) -> Double = { $0 }) {
        center = unit(baseline.center)
        let reach = Self.width * baseline.spread
        range = unit(baseline.center - reach)...unit(baseline.center + reach)
    }

    /// For values that cannot be below 0. Nil with fewer than `Baseline.minimumCount` of them.
    init?(_ values: [Double], minimumSpread: Double) {
        guard let baseline = Baseline(values, minimumSpread: minimumSpread) else { return nil }
        let norm = PersonalNorm(baseline)
        center = norm.center
        range = norm.range.clamped(to: 0...(.infinity))
    }

    /// Minutes of sleep that are usual before a day.
    static func sleep(before day: DayNumber, among nights: [Night]) -> PersonalNorm? {
        let earlier = nights.filter { $0.day < day && $0.day >= day - Baseline.nights }
        return PersonalNorm(
            earlier.compactMap(\.minutesAsleep).map(Double.init), minimumSpread: TodayDay.minimumSpreads[.sleep] ?? 0)
    }
}

extension [CalendarDay: Night] {
    /// The nights a norm is made of, as in recovery: without those that were clearly off.
    func usual(_ recoveries: [CalendarDay: Recovery]) -> [Night] {
        filter { day, _ in (recoveries[day]?.signals ?? .usual) == .usual }.map(\.value)
    }
}
