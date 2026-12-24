/// Aerobic fitness in ml/kg/min: from the strap when it has one, else an estimate without any exercise test (Jurca
/// 2005, unstrap `calculations.md` §12).
public struct VO2Max: Equatable, Codable, Sendable {
    public enum Rules {
        static let believable = 20.0...90.0
        /// An older value of the strap no longer describes the user.
        static let strapDays = 90
        static let ages = 20...79
        static let restingNights = 7
        static let restingDays = 14
        static let minimumRestingNights = 5
        static let activityDays = 28
        static let minimumActivityDays = 7
        /// Millilitres per kilogram and minute in one MET.
        static let perMET = 3.5
        /// Standard error of the formula, in MET.
        static let errorMETs = 1.45
    }

    public enum Source: String, Codable, Sendable {
        /// Worked out by the strap in a training.
        case strap
        /// The strap repeats its last valid value after every training. When it was measured is not known.
        case strapLastValid
        case estimate
    }

    /// One the strap gave after a training.
    public struct Reading: Equatable, Sendable {
        public let day: DayNumber
        public let measured: Double?
        public let lastValid: Double?

        public init(day: DayNumber, measured: Double?, lastValid: Double?) {
            self.day = day
            self.measured = measured
            self.lastValid = lastValid
        }
    }

    public struct Person: Equatable, Sendable {
        public let age: Int?
        public let sex: Sex?
        public let heightCentimetres: Double?
        public let weightKilograms: Double?

        public init(age: Int?, sex: Sex?, heightCentimetres: Double?, weightKilograms: Double?) {
            self.age = age
            self.sex = sex
            self.heightCentimetres = heightCentimetres
            self.weightKilograms = weightKilograms
        }
    }

    public enum ProfileField: String, CaseIterable, Codable, Sendable {
        case age, sex, height, weight
    }

    /// Why there is no estimate.
    public enum Withheld: Equatable, Codable, Sendable {
        /// In the order of `ProfileField`.
        case profileIncomplete([ProfileField])
        /// The formula was made for ages from 20 to 79.
        case ageOutOfRange
        /// Valid nights of the last two weeks.
        case tooFewNights(have: Int, need: Int)
        /// Worn days of the last four weeks.
        case tooFewDays(have: Int, need: Int)
        /// The formula gives something no human has.
        case unbelievable
    }

    /// The estimate and everything it is made of.
    public struct Estimate: Equatable, Codable, Sendable {
        public let value: Int
        /// One standard error to either side: about two of three people are inside.
        public let range: ClosedRange<Int>
        public let age: Int
        public let bodyMassIndex: Double
        /// The median of the last nights.
        public let restingHeartRate: Double
        /// Minutes of at least moderate effort in trainings.
        public let weeklyMinutes: Double
        /// What the formula adds for them, in MET.
        public let activityScore: Double
    }

    public let day: DayNumber
    public let value: Int?
    /// Nil without a value.
    public let source: Source?
    /// The day of the training the strap's value came with, or `day` for an estimate.
    public let measuredOn: DayNumber?
    /// Only for an estimate: the strap does not say how sure it is.
    public var range: ClosedRange<Int>? { source == .estimate ? estimate?.range : nil }
    /// Known also next to a value of the strap, for comparison.
    public let estimate: Estimate?
    /// Why there is no estimate. Without a value of the strap also why there is no value.
    public let withheld: Withheld?

    /// `readings`, `nights` and `loads` may be in any order and reach beyond the days that count.
    public init(on day: DayNumber, readings: [Reading], person: Person, nights: [Night], loads: [DailyLoad]) {
        self.day = day
        let result = Self.estimate(on: day, person: person, nights: nights, loads: loads)
        estimate = try? result.get()
        if case .failure(let error) = result { withheld = error.reason } else { withheld = nil }

        let recent = readings.filter { $0.day <= day && $0.day > day - Rules.strapDays }.sorted { $0.day > $1.day }
        func latest(_ value: (Reading) -> Double?) -> (value: Int, day: DayNumber)? {
            recent.compactMap { reading in
                value(reading).flatMap { Rules.believable.contains($0) ? (Int($0.rounded()), reading.day) : nil }
            }.first
        }
        if let strap = latest(\.measured) {
            (value, source, measuredOn) = (strap.value, .strap, strap.day)
        } else if let strap = latest(\.lastValid) {
            (value, source, measuredOn) = (strap.value, .strapLastValid, strap.day)
        } else if let estimate {
            (value, source, measuredOn) = (estimate.value, .estimate, day)
        } else {
            (value, source, measuredOn) = (nil, nil, nil)
        }
    }

    private struct Failure: Error {
        let reason: Withheld
    }

    private static func estimate(
        on day: DayNumber, person: Person, nights: [Night], loads: [DailyLoad]
    ) -> Result<Estimate, Failure> {
        func failure(_ reason: Withheld) -> Result<Estimate, Failure> { .failure(Failure(reason: reason)) }
        guard let age = person.age, let sex = person.sex, let height = person.heightCentimetres, height > 0,
            let weight = person.weightKilograms, weight > 0
        else {
            return failure(
                .profileIncomplete(
                    ProfileField.allCases.filter { field in
                        switch field {
                        case .age: person.age == nil
                        case .sex: person.sex == nil
                        case .height: (person.heightCentimetres ?? 0) <= 0
                        case .weight: (person.weightKilograms ?? 0) <= 0
                        }
                    }))
        }
        guard Rules.ages.contains(age) else { return failure(.ageOutOfRange) }
        let resting = nights.filter { $0.day <= day && $0.day > day - Rules.restingDays }
            .sorted { $0.day > $1.day }.compactMap(NightSignal.restingHeartRate.value(of:))
        guard resting.count >= Rules.minimumRestingNights,
            let restingRate = Statistics.median(Array(resting.prefix(Rules.restingNights)))
        else { return failure(.tooFewNights(have: resting.count, need: Rules.minimumRestingNights)) }
        let worn = loads.filter { $0.isWorn && $0.day <= day && $0.day > day - Rules.activityDays }
        guard worn.count >= Rules.minimumActivityDays else {
            return failure(.tooFewDays(have: worn.count, need: Rules.minimumActivityDays))
        }

        let effort = worn.flatMap(\.trainings).reduce(0) { $0 + $1.effortMinutes }
        let weekly = Double(effort) * 7 / Double(worn.count)
        let activity = activityScore(weeklyMinutes: weekly)
        let index = weight / (height * height / 10_000)
        let mets =
            (sex == .male ? 2.77 : 0) - 0.10 * Double(age) - 0.17 * index - 0.03 * restingRate + activity + 18.07
        let value = mets * Rules.perMET
        guard Rules.believable.contains(value) else { return failure(.unbelievable) }
        let error = Rules.errorMETs * Rules.perMET
        return .success(
            Estimate(
                value: Int(value.rounded()), range: Int((value - error).rounded())...Int((value + error).rounded()),
                age: age, bodyMassIndex: index, restingHeartRate: restingRate, weeklyMinutes: weekly,
                activityScore: activity))
    }

    /// The formula asks the user; here the trainings of the last four weeks answer.
    static func activityScore(weeklyMinutes: Double) -> Double {
        switch weeklyMinutes {
        case 180.nextUp...: 3.03
        case 60...: 1.76
        case 20...: 1.06
        default: 0
        }
    }
}
