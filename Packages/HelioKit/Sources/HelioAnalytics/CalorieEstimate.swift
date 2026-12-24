/// Calories of a workout the strap counted none for: §11 of unstrap's calculations. Resting burn after Mifflin-St Jeor
/// plus, for the share of the heart rate reserve used, the same share of the way from rest to VO2max.
public enum CalorieEstimate {
    public enum Rules {
        /// Used without an estimate of the fitness.
        public static let typicalVO2Max = 35.0
        /// Millilitres per kilogram and minute in one MET.
        static let perMET = 3.5
        static let highestReserve = 1.2
    }

    /// Nil without weight, height, age or time. The resting burn of an unknown sex is halfway.
    public static func kilocalories(
        activeSeconds: Int, averageHeartRate: Double, reserve: HeartRateReserve, person: VO2Max.Person,
        vo2Max: Double?
    ) -> Int? {
        guard activeSeconds > 0, let weight = person.weightKilograms, weight > 0,
            let height = person.heightCentimetres, height > 0, let age = person.age
        else { return nil }
        let sexTerm: Double =
            switch person.sex {
            case .male: 5
            case .female: -161
            case nil: -78
            }
        let restingPerMinute = (10 * weight + 6.25 * height - 5 * Double(age) + sexTerm) / 1440
        let share = (averageHeartRate - reserve.resting) / (Double(reserve.maximum) - reserve.resting)
        let used = min(Rules.highestReserve, max(0, share))
        // MET - 1 is that share of VO2max above one MET; one MET is 3.5 ml, and 200 ml are one kcal.
        let extraPerMinute = used * max(0, (vo2Max ?? Rules.typicalVO2Max) - Rules.perMET) * weight / 200
        return Int(((restingPerMinute + extraPerMinute) * Double(activeSeconds) / 60).rounded())
    }
}
