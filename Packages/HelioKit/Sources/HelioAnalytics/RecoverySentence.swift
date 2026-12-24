import Foundation
import HelioLanguage

extension Recovery {
    /// A contributor is named when it moved the result by at least this many points.
    static let noticeableImpact = 3.0
    static let namedContributors = 2

    /// One sentence on what shaped the result, or why there is none. It describes the measurements and gives
    /// no advice.
    public var sentence: String {
        if let withheld { return withheld.sentence }
        switch limit?.reason {
        case .alert: return localized(.Analytics.sentenceLimitedAlert)
        case .lowSignal(let kind):
            if let phrase = contributor(kind)?.phrase {
                return localized(.Analytics.sentenceLimitedSignal(phrase: phrase))
            }
        case nil: break
        }

        let named =
            contributors
            .filter { abs($0.impact ?? 0) >= Self.noticeableImpact }
            .sorted { abs($0.impact ?? 0) > abs($1.impact ?? 0) }
            .prefix(Self.namedContributors)
            .map { (phrase: $0.phrase, isRaising: ($0.impact ?? 0) > 0) }
        guard let first = named.first else { return localized(.Analytics.sentenceNone) }
        guard named.count > 1, let second = named.last else {
            return localized(
                first.isRaising
                    ? .Analytics.sentenceRaisesOne(phrase: first.phrase)
                    : .Analytics.sentenceLowersOne(phrase: first.phrase))
        }
        let (one, other) = (first.phrase, second.phrase)
        let sentence: LocalizedStringResource =
            switch (first.isRaising, second.isRaising) {
            case (true, true): .Analytics.sentenceRaisesTwo(first: one, second: other)
            case (false, false): .Analytics.sentenceLowersTwo(first: one, second: other)
            case (true, false): .Analytics.sentenceRaisesLowers(first: one, second: other)
            case (false, true): .Analytics.sentenceLowersRaises(first: one, second: other)
            }
        return localized(sentence)
    }
}

extension Recovery.Contributor {
    /// What happened, as the subject of a sentence. Agrees with the side of `usualScore` the score is on.
    fileprivate var phrase: String {
        let isGood = (score ?? 0) > Recovery.usualScore
        let isHigher = (value ?? 0) > (usual ?? 0)
        let resource: LocalizedStringResource =
            switch kind {
            case .hrv:
                // The week can outweigh a single night that went the other way.
                switch (isGood, isGood == isHigher) {
                case (true, true): .Analytics.phraseHrvHigher
                case (true, false): .Analytics.phraseHrvHigherRecent
                case (false, true): .Analytics.phraseHrvLower
                case (false, false): .Analytics.phraseHrvLowerRecent
                }
            case .restingHeartRate: isGood ? .Analytics.phraseHeartRateLower : .Analytics.phraseHeartRateHigher
            case .sleep: isGood ? .Analytics.phraseSleepGood : .Analytics.phraseSleepWeak
            case .sleepBalance:
                isGood
                    ? (value == 0 ? .Analytics.phraseDebtNone : .Analytics.phraseDebtSmall) : .Analytics.phraseDebt
            case .skinTemperature:
                isHigher ? .Analytics.phraseTemperatureHigher : .Analytics.phraseTemperatureLower
            case .breathingRate: isHigher ? .Analytics.phraseBreathingFaster : .Analytics.phraseBreathingSlower
            case .previousLoad: isGood ? .Analytics.phraseLoadModerate : .Analytics.phraseLoadHigh
            case .bloodOxygen: isGood ? .Analytics.phraseOxygenUsual : .Analytics.phraseOxygenLow
            case .lowestHeartRateTiming: isGood ? .Analytics.phraseLowestEarly : .Analytics.phraseLowestLate
            }
        return localized(resource)
    }
}

extension Recovery.Withheld {
    fileprivate var sentence: String {
        switch self {
        case .tooFewNights(let have, let need):
            return localized(.Analytics.withheldTooFewNights(have: have, need: need))
        case .noNight: return localized(.Analytics.withheldNoNight)
        case .nightNotValid(let shortfalls):
            let names = Night.Shortfall.allCases.filter(shortfalls.contains).map(\.name)
            return localized(.Analytics.withheldTooLittleData(names: names.joined(separator: ", ")))
        case .noMainSignal: return localized(.Analytics.withheldNoMainSignal)
        }
    }
}

extension Night.Shortfall {
    fileprivate var name: String {
        switch self {
        case .sleep: localized(.Analytics.shortfallSleep)
        case .rmssd: "HRV"
        case .heartRate: localized(.Analytics.shortfallHeartRate)
        }
    }
}
