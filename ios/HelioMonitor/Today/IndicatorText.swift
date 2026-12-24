import Foundation
import HelioAnalytics
import HelioLanguage

/// The words of the scores. Numbers and limits in them follow docs/en/SCORES.md.
extension Indicator {
    static func score(_ value: Int) -> MeasureReading { .percent(value) }

    static func fitness(_ value: Int) -> MeasureReading {
        MeasureReading("\(value)", "ml/kg/min", spoken: localized(.Today.vo2MaxSpoken(value: value)))
    }

    static func date(_ day: DayNumber) -> String {
        let style = Date.FormatStyle(locale: Wording.locale).day().month(.abbreviated)
        return DayClock().noon(of: day).formatted(style)
    }

    /// What the number is, in one or two sentences.
    var explanation: String {
        switch self {
        case .sleepScore: localized(.Today.explanationSleepScore)
        case .readiness: localized(.Today.explanationReadiness)
        case .energy: localized(.Today.explanationEnergy)
        case .loadFocus: localized(.Today.explanationLoadFocus)
        case .vo2Max: localized(.Today.explanationVo2Max)
        }
    }

    /// "Jak to liczymy": inputs, formula in short, source and limits.
    var method: [String] {
        switch self {
        case .sleepScore:
            [
                localized(.Today.methodSleepScoreSource),
                localized(.Today.methodSleepScoreFormula),
                localized(.Today.methodSleepScoreLimits),
            ]
        case .readiness:
            [
                localized(.Today.methodReadinessData),
                localized(.Today.methodReadinessResult),
                localized(.Today.methodReadinessLoad),
                localized(.Today.methodReadinessHard),
                localized(.Today.methodReadinessAdvice),
                localized(.Today.methodReadinessLimits),
            ]
        case .energy:
            [
                localized(.Today.methodEnergyData),
                localized(.Today.methodEnergyRecharge),
                localized(.Today.methodEnergyStress),
                localized(.Today.methodEnergySignals),
                localized(.Today.methodEnergyLimits),
            ]
        case .loadFocus:
            [
                localized(.Today.methodLoadFocusData),
                localized(.Today.methodLoadFocusGroups),
                localized(.Today.methodLoadFocusShort),
                localized(.Today.methodLoadFocusLimits),
            ]
        case .vo2Max:
            [
                localized(.Today.methodVo2MaxSource),
                localized(.Today.methodVo2MaxFormula),
                localized(.Today.methodVo2MaxInputs),
                localized(.Today.methodVo2MaxLimits),
            ]
        }
    }
}

extension LoadParts.Kind {
    var title: String {
        switch self {
        case .lowAerobic: localized(.Today.loadLowAerobic)
        case .highAerobic: localized(.Today.loadHighAerobic)
        case .anaerobic: localized(.Today.loadAnaerobic)
        }
    }

    var tint: ColorToken {
        switch self {
        case .lowAerobic: DS.Palette.hrv
        case .highAerobic: DS.Palette.workout
        case .anaerobic: DS.Palette.heartRate
        }
    }

    fileprivate var missingText: String {
        switch self {
        case .lowAerobic: localized(.Today.loadMissingLowAerobic)
        case .highAerobic: localized(.Today.loadMissingHighAerobic)
        case .anaerobic: localized(.Today.loadMissingAnaerobic)
        }
    }
}

extension LoadFocus {
    var summary: String {
        if let withheld {
            switch withheld {
            case .noMaximumHeartRate: return localized(.Today.loadNoMaximumHeartRate)
            case .tooFewDays(let have, let need): return localized(.Today.loadTooFewDays(have: have, need: need))
            case .tooFewTrainingDays(let have, let need):
                return localized(.Today.loadTooFewTrainingDays(have: have, need: need))
            }
        }
        return missing.first?.missingText ?? localized(.Today.loadEnough)
    }

    func percent(_ kind: LoadParts.Kind) -> String? {
        share(of: kind).map { "\(Int(($0 * 100).rounded()))%" }
    }
}

extension VO2Max {
    /// Where the value comes from.
    var sourceText: String? {
        guard let source, let measuredOn else { return nil }
        return switch source {
        case .strap: localized(.Today.vo2MaxSourceStrap(date: Indicator.date(measuredOn)))
        case .strapLastValid: localized(.Today.vo2MaxSourceLastValid(date: Indicator.date(measuredOn)))
        case .estimate:
            range.map { localized(.Today.vo2MaxSourceEstimateRange(low: $0.lowerBound, high: $0.upperBound)) }
                ?? localized(.Today.vo2MaxSourceEstimate)
        }
    }
}

extension VO2Max.Withheld {
    var text: String {
        switch self {
        case .profileIncomplete(let fields):
            localized(.Today.vo2MaxWithheldProfile(fields: fields.map(\.title).joined(separator: ", ")))
        case .ageOutOfRange: localized(.Today.vo2MaxWithheldAge)
        case .tooFewNights(let have, let need): localized(.Today.vo2MaxWithheldNights(have: have, need: need))
        case .tooFewDays(let have, let need): localized(.Today.loadTooFewDays(have: have, need: need))
        case .unbelievable: localized(.Today.vo2MaxWithheldUnbelievable)
        }
    }
}

extension VO2Max.ProfileField {
    fileprivate var title: String {
        switch self {
        case .age: localized(.Today.profileAge)
        case .sex: localized(.Today.profileSex)
        case .height: localized(.Today.profileHeight)
        case .weight: localized(.Today.profileWeight)
        }
    }
}

extension Energy.Withheld {
    var text: String {
        switch self {
        case .noSleepYet: localized(.Today.energyWithheldNoSleep)
        case .notWorn: localized(.Today.energyWithheldNotWorn)
        case .imported: localized(.Today.energyWithheldImported)
        case .noMaximumHeartRate: localized(.Today.loadNoMaximumHeartRate)
        }
    }
}

extension SleepScore.Withheld {
    var text: String {
        switch self {
        case .noNight: localized(.Today.sleepScoreWithheldNoNight)
        case .unknownLength: localized(.Today.sleepScoreWithheldUnknownLength)
        }
    }
}

extension TodayDay {
    /// The readiness sentence. While recovery is learning, with the same count of nights as its card.
    var readinessMessage: String? {
        if indicators.readiness?.score == nil, case .learning(let nights, let needed) = state {
            return localized(.Today.readinessNoRecovery(nights: nights, needed: needed))
        }
        return indicators.readiness?.sentence
    }
}

extension TodayIndicators {
    struct Part: Identifiable, Equatable {
        let title: String
        let value: String?
        var id: String { title }
    }

    func hasValue(_ indicator: Indicator) -> Bool {
        switch indicator {
        case .sleepScore: sleepScore?.value != nil
        case .readiness: readiness?.score != nil
        case .energy: energy?.latest != nil || energy?.atWake != nil
        case .loadFocus: loadFocus != nil && loadFocus?.withheld == nil
        case .vo2Max: vo2Max?.value != nil
        }
    }

    /// What the number of this day is made of.
    func parts(_ indicator: Indicator) -> [Part] {
        func whole(_ value: Double) -> String { "\(Int(value.rounded()))" }
        func percent(_ value: Double) -> String { Wording.percent(Int(value.rounded())) }
        func minutes(_ value: Int) -> String { TrendKind.sleep.text(Double(value) / 60) }
        switch indicator {
        case .sleepScore:
            guard let score = sleepScore else { return [] }
            return [
                Part(title: localized(.Today.partSleep), value: score.minutesAsleep.map(minutes)),
                Part(title: localized(.Today.partSleepNeed), value: minutes(score.minutesNeeded)),
                Part(title: localized(.Today.partDuration), value: score.duration.map(percent)),
                Part(title: localized(.Today.partAwake), value: score.minutesAwake.map(minutes)),
                Part(title: localized(.Today.partContinuity), value: score.continuity.map(percent)),
            ]
        case .readiness:
            guard let readiness else { return [] }
            var parts = [
                Part(title: localized(.Today.partRecoveryNoLoad), value: readiness.recovery.map(Wording.percent)),
                Part(
                    title: localized(.Today.partRecentLoad),
                    value: readiness.load.map { "−\(localized(.Today.partPoints(count: $0.points)))" }),
                Part(
                    title: localized(.Today.partHardTraining),
                    value: "−\(localized(.Today.partPoints(count: readiness.lastHardTraining?.points ?? 0)))"),
            ]
            if let load = readiness.load {
                parts.append(Part(title: localized(.Today.partAverage7), value: whole(load.fatigue)))
                parts.append(Part(title: localized(.Today.partAverage42), value: whole(load.fitness)))
            }
            if let hard = readiness.lastHardTraining {
                parts.append(
                    Part(
                        title: localized(.Today.partSinceHard),
                        value: localized(
                            .Today.partSinceHardValue(since: whole(hard.hoursSince), needed: whole(hard.hoursNeeded)))))
            }
            if !readiness.isYesterdayMeasured {
                parts.append(Part(title: localized(.Today.partNote), value: localized(.Today.partYesterdayNotWorn)))
            }
            return parts
        case .energy:
            guard let energy, energy.withheld == nil else { return [] }
            var parts = [
                Part(title: localized(.Today.partAfterWake), value: energy.atWake.map(Wording.percent)),
                Part(
                    title: localized(.Today.partHighLow),
                    value: energy.highest.flatMap { high in
                        energy.lowest.map {
                            localized(.Today.partHighLowValue(high: Wording.percent(high), low: Wording.percent($0)))
                        }
                    }),
                Part(
                    title: localized(.Today.partSleepAdded),
                    value: "+\(localized(.Today.partPoints(count: Int(energy.recharged.rounded()))))"),
                Part(
                    title: localized(.Today.partExerciseTook),
                    value: "−\(localized(.Today.partPoints(count: Int(energy.drained.exercise.rounded()))))"),
                Part(
                    title: localized(.Today.partStressTook),
                    value: "−\(localized(.Today.partPoints(count: Int(energy.drained.stress.rounded()))))"),
                Part(
                    title: localized(.Today.partLiving),
                    value: "−\(localized(.Today.partPoints(count: Int(energy.drained.living.rounded()))))"),
                Part(
                    title: localized(.Today.partStressThreshold),
                    value: localized(
                        energy.isThresholdPersonal
                            ? .Today.partThresholdPersonal(value: percent(energy.stressThreshold))
                            : .Today.partThresholdDefault(value: percent(energy.stressThreshold)))),
            ]
            if energy.isEstimated {
                parts.append(Part(title: localized(.Today.partNote), value: localized(.Today.partNightNotWorn)))
            }
            return parts
        case .loadFocus:
            guard let loadFocus else { return [] }
            return LoadParts.Kind.allCases.map { kind in
                Part(
                    title: kind.title,
                    value: loadFocus.percent(kind).map {
                        "\($0), TRIMP \(whole(loadFocus.load[kind]))"
                    })
            } + [
                Part(title: localized(.Today.partTrainingDays), value: "\(loadFocus.trainingDays)"),
                Part(
                    title: localized(.Today.partWornDays),
                    value: localized(.Today.partWornDaysValue(worn: loadFocus.wornDays, total: LoadFocus.days))),
            ]
        case .vo2Max:
            guard let result = vo2Max, let estimate = result.estimate else {
                return vo2Max?.withheld.map { [Part(title: localized(.Today.partNoEstimate), value: $0.text)] } ?? []
            }
            return [
                Part(title: localized(.Today.partAppEstimate), value: "\(estimate.value)"),
                Part(title: localized(.Today.partAge), value: "\(estimate.age)"),
                Part(
                    title: "BMI",
                    value: estimate.bodyMassIndex.formatted(
                        .number.precision(.fractionLength(1)).locale(Wording.locale))),
                Part(title: localized(.Today.partRestingHeartRate), value: whole(estimate.restingHeartRate)),
                Part(title: localized(.Today.partWeeklyMinutes), value: whole(estimate.weeklyMinutes)),
            ]
        }
    }
}
