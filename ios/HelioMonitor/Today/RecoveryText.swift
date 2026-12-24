import Foundation
import HelioAnalytics
import HelioLanguage

// Polish wording of a recovery result. It compares nights with each other and never judges health.

extension RecoveryState {
    /// - Parameter isWaitingForNight: The strap was not read today, so nobody knows yet if there is a night.
    init(_ recovery: Recovery?, night: Night?, isWaitingForNight: Bool) {
        guard let recovery else {
            self = .missing(reason: localized(.Today.recoveryNoData))
            return
        }
        if let score = recovery.score {
            self = .score(
                score, verdict: Recovery.verdict(score),
                reason: [recovery.sentence, recovery.learningNote].compactMap(\.self).joined(separator: " "))
        } else if case .tooFewNights(let have, let need)? = recovery.withheld {
            self = .learning(nights: min(have + (night?.isValid == true ? 1 : 0), need), needed: need)
        } else if recovery.withheld == .noNight, isWaitingForNight {
            self = .missing(reason: localized(.Today.recoveryNoNightYet))
        } else {
            self = .missing(reason: recovery.sentence)
        }
    }
}

extension Recovery {
    /// From these scores up. 80 is a usual night, about 84 a usual one without sleep debt.
    enum Verdicts {
        static let better = 87
        static let usual = 70
        static let weaker = 50
    }

    static func verdict(_ score: Int) -> String {
        switch score {
        case Verdicts.better...: localized(.Today.verdictBetter)
        case Verdicts.usual...: localized(.Today.verdictUsual)
        case Verdicts.weaker...: localized(.Today.verdictWeaker)
        default: localized(.Today.verdictMuchWeaker)
        }
    }

    /// The HRV average of the last days is only rough with fewer nights.
    static let steadyWeekNights = 5

    var learningNote: String? {
        phase == .learning
            ? localized(.Today.recoveryLearningNote(nights: baselineNights, full: Self.fullNights)) : nil
    }

    /// How the contributors add up. Nil without a score.
    var calculation: String? {
        guard let score else { return nil }
        let sum = contributors.compactMap(\.impact).reduce(0, +)
        let usual = Wording.percent(Self.usualScore)
        let change = Wording.signed(sum)
        guard let limit else {
            return localized(.Today.calculationPlain(usual: usual, sum: change, score: Wording.percent(score)))
        }
        let cap = Wording.percent(limit.score)
        return switch limit.reason {
        case .alert: localized(.Today.calculationLimitedAlert(usual: usual, sum: change, limit: cap))
        case .lowSignal(let kind):
            localized(
                .Today.calculationLimitedSignal(usual: usual, sum: change, limit: cap, name: kind.nameInSentence))
        }
    }

    /// What the comparison rests on.
    var basis: [String] {
        var facts = [
            baselineNights == 0
                ? localized(.Today.basisNone) : localized(.Today.basisNights(count: baselineNights))
        ]
        if let learningNote { facts.append(localized(.Today.recoveryLearningNoteMayChange(note: learningNote))) }
        if let weekNights {
            facts.append(
                localized(
                    weekNights < Self.steadyWeekNights
                        ? .Today.basisWeekShort(count: weekNights) : .Today.basisWeek(count: weekNights)))
        } else {
            facts.append(localized(.Today.basisWeekNone))
        }
        switch signals {
        case .usual: facts.append(localized(.Today.basisSignalsUsual))
        case .watch: facts.append(localized(.Today.basisSignalsWatch))
        case .alert: facts.append(localized(.Today.basisSignalsAlert))
        case nil: facts.append(localized(.Today.basisSignalsUnknown))
        }
        return facts
    }
}

extension Recovery.Contributor.Kind {
    var title: String {
        switch self {
        case .hrv: "HRV"
        case .restingHeartRate: localized(.Today.contributorRestingHeartRate)
        case .sleep: localized(.Today.contributorSleep)
        case .sleepBalance: localized(.Today.contributorSleepBalance)
        case .skinTemperature: localized(.Today.contributorSkinTemperature)
        case .breathingRate: localized(.Today.contributorBreathing)
        case .previousLoad: localized(.Today.contributorPreviousLoad)
        case .bloodOxygen: "SpO₂"
        case .lowestHeartRateTiming: localized(.Today.contributorLowestHeartRateTiming)
        }
    }

    /// The title without a capital letter, except for abbreviations.
    var nameInSentence: String {
        switch self {
        case .hrv, .bloodOxygen: title
        default: title.prefix(1).lowercased() + title.dropFirst()
        }
    }

    /// Whose colour and symbol it takes.
    var measure: Measure {
        switch self {
        case .hrv: .hrv
        case .restingHeartRate, .previousLoad, .lowestHeartRateTiming: .restingHeartRate
        case .sleep, .sleepBalance: .sleep
        case .skinTemperature: .skinTemperature
        case .breathingRate: .respiration
        case .bloodOxygen: .spo2
        }
    }

    fileprivate func text(_ value: Double) -> String {
        switch self {
        case .sleepBalance:
            value.rounded() == 0
                ? localized(.Today.contributorDebtNone)
                : localized(.Today.contributorDebt(length: Measure.sleep.text(value)))
        case .previousLoad: "\(Int(value.rounded()))"
        case .lowestHeartRateTiming: localized(.Today.contributorOfNight(percent: Int(value.rounded())))
        default: measure.text(value)
        }
    }
}

extension Recovery.Contributor {
    /// "58 ms", nil when it was not measured.
    var valueText: String? { value.map(kind.text) }

    /// "zwykle 51 ms", "potrzeba 8 h".
    var usualText: String? {
        usual.map {
            localized(
                kind == .sleep
                    ? .Today.contributorNeed(value: kind.text($0)) : .Today.contributorUsual(value: kind.text($0)))
        }
    }

    /// "+3,4", nil without an influence.
    var impactText: String? {
        kind.weight == 0 ? nil : impact.map(Wording.signed)
    }

    /// How it counted, or why it did not.
    var note: String {
        switch missing {
        case .notMeasured: return localized(.Today.contributorNotMeasured)
        case .nightNotValid: return localized(.Today.contributorNightNotValid)
        case .tooLittleHistory(let have, let need):
            return localized(
                kind == .previousLoad
                    ? .Today.contributorHistoryDays(have: have, need: need)
                    : .Today.contributorHistoryNights(have: have, need: need))
        case nil:
            let weight = kind.weight
            guard let score = score.map(Wording.percent) else {
                return localized(
                    weight == 0
                        ? .Today.contributorNoScoreUnweighted : .Today.contributorNoScoreWeighted(weight: weight))
            }
            return localized(
                weight == 0
                    ? .Today.contributorScoreUnweighted(score: score)
                    : .Today.contributorScoreWeighted(score: score, weight: weight))
        }
    }

    var accessibilityText: String {
        var influence: String?
        if let impact, impactText != nil {
            let points = Wording.decimal(abs(impact))
            influence =
                points == Wording.decimal(0)
                ? localized(.Today.contributorNoEffect)
                : localized(
                    impact > 0
                        ? .Today.contributorRaises(points: points) : .Today.contributorLowers(points: points))
        }
        return Wording.spoken(
            [kind.title, valueText ?? localized(.Common.noDataInline), usualText, note, influence]
                .compactMap(\.self).joined(separator: ", "))
    }
}
