import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioSync

/// The wording of workouts.
enum WorkoutText {
    /// "24:31", "1:02:05".
    static func clock(_ seconds: Int) -> String {
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        let end = (rest < 10 ? "0" : "") + "\(rest)"
        return hours > 0 ? "\(hours):" + (minutes < 10 ? "0" : "") + "\(minutes):\(end)" : "\(minutes):\(end)"
    }

    /// "1 godzina 2 minuty 5 sekund".
    static func spokenClock(_ seconds: Int) -> String {
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        var parts: [String] = []
        if hours > 0 { parts.append(localized(.Common.spokenHours(count: hours))) }
        if minutes > 0 { parts.append(localized(.Common.spokenMinutes(count: minutes))) }
        if rest > 0 || parts.isEmpty { parts.append(localized(.Common.spokenSeconds(count: rest))) }
        return parts.joined(separator: " ")
    }

    static func time(_ seconds: Int) -> MeasureReading {
        MeasureReading(clock(seconds), "", spoken: spokenClock(seconds))
    }

    static func heartRate(_ value: Double?) -> MeasureReading? { value.map { Measure.liveHeartRate.reading($0) } }

    /// "śr. 142 ud./min".
    static func average(_ value: Double?) -> String {
        value.map { localized(.Workout.average(rate: Measure.liveHeartRate.text($0))) }
            ?? localized(.Workout.averageNone)
    }

    /// "17:32–18:20".
    static func interval(_ times: Range<Int>, timeZone: TimeZone = .current) -> String {
        [times.lowerBound, times.upperBound].map { time in
            Wording.time(Date(timeIntervalSince1970: TimeInterval(time)), timeZone: timeZone)
        }.joined(separator: "–")
    }

    /// How the kind is known.
    /// - Parameter place: Where the workout was.
    static func kindSource(_ label: WorkoutKindLabel?, place: String? = nil, isImported: Bool = false) -> String {
        switch label?.source {
        case .manual: label?.kind == nil ? localized(.Workout.sourceManualNone) : localized(.Workout.sourceManual)
        case .sport: isImported ? localized(.Workout.sourceSportZepp) : localized(.Workout.sourceSportStrap)
        case .place:
            place.map { localized(.Workout.sourcePlaceNamed(place: $0)) } ?? localized(.Workout.sourcePlace)
        case .hour, .hourBeforeRules: localized(.Workout.sourceHour)
        case nil: localized(.Workout.sourceUnknown)
        }
    }

    /// A row of the list for VoiceOver.
    /// - Parameter partner: The name the user gave.
    static func spoken(_ entry: WorkoutEntry, moment: String, partner: String? = nil) -> String {
        let parts = [
            entry.title, entry.company?.phrase(partner: partner), entry.unusualSport, moment, entry.source,
            entry.activeSeconds.map(spokenClock) ?? localized(.Workout.spokenTimeUnknown),
            heartRate(entry.averageHeartRate).map { localized(.Workout.spokenAverage(rate: $0.spoken)) }
                ?? localized(.Workout.averageNone),
            entry.shownCalories.map { calories in
                let spoken = localized(.Common.spokenKilocalories(count: calories.value))
                return calories.isEstimate ? localized(.Workout.spokenCaloriesEstimate(calories: spoken)) : spoken
            },
        ]
        return parts.compactMap(\.self).joined(separator: ", ")
    }

    /// - Parameter unnamed: How many have no kind.
    static func listHint(unnamed: Int) -> String {
        let hint = localized(.Workout.listHint)
        guard unnamed > 0 else { return hint }
        return "\(localized(.Workout.listUnnamed(count: unnamed))) \(hint)"
    }

    /// What the user is asked before a workout is deleted.
    static func deletion(_ entry: WorkoutEntry) -> String {
        var parts: [String] = []
        if entry.phone != nil { parts.append(localized(.Workout.deletePhone)) }
        if entry.isImported {
            parts.append(localized(.Workout.deleteZepp))
        } else if !entry.strap.isEmpty {
            parts.append(localized(.Workout.deleteStrap))
        }
        return (parts + [localized(.Workout.deleteFinal)]).joined(separator: " ")
    }

    /// What the list leaves out. Nil: nothing.
    static func listNote(hidden: Int) -> String? {
        guard hidden > 0 else { return nil }
        let minutes = StrapTrainings.Rules.minimumActiveSeconds / 60
        return localized(.Workout.listHidden(count: hidden, minutes: "\(minutes)"))
    }

    /// "412 kcal", "≈ 412 kcal" for an estimate.
    static func calories(_ value: Int, isEstimate: Bool) -> String {
        "\(isEstimate ? "≈ " : "")\(value) kcal"
    }

    /// "5,2 km", "850 m".
    static func distance(_ metres: Double) -> String {
        metres < 1000 ? "\(Int(metres.rounded())) m" : "\(Wording.decimal(metres / 1000)) km"
    }

    /// "2 przerwy, razem 2:14". Nil without a break in the measurement.
    static func gaps(_ figures: WorkoutFigures) -> String? {
        guard !figures.gaps.isEmpty else { return nil }
        return localized(.Workout.gaps(count: figures.gaps.count, time: clock(figures.missingSeconds)))
    }
}

/// The five zones and the time below them, as rungs of one ladder.
enum ZoneRung: Int, CaseIterable, Identifiable {
    case below = 0
    case one, two, three, four, five

    var id: Int { rawValue }
    var zone: HeartRateZone? { HeartRateZone(rawValue: rawValue) }

    init(heartRate: Int, maximum: MaximumHeartRate) {
        let zone = HeartRateZone(heartRate: Double(heartRate), maximum: maximum)
        self = zone.flatMap { ZoneRung(rawValue: $0.rawValue) } ?? .below
    }

    var title: String {
        self == .below ? localized(.Workout.zoneBelow) : localized(.Workout.zoneTitle(number: rawValue))
    }

    /// How hard it is, not how good.
    var effort: String {
        switch self {
        case .below: localized(.Workout.zoneEffortBelow)
        case .one: localized(.Workout.zoneEffortOne)
        case .two: localized(.Workout.zoneEffortTwo)
        case .three: localized(.Workout.zoneEffortThree)
        case .four: localized(.Workout.zoneEffortFour)
        case .five: localized(.Workout.zoneEffortFive)
        }
    }

    /// "124–141", "od 162", "do 89".
    func limits(maximum: MaximumHeartRate) -> String {
        guard let zone else {
            return localized(.Workout.zoneLimitUpTo(rate: HeartRateZone.one.lowerLimit(maximum: maximum) - 1))
        }
        let low = zone.lowerLimit(maximum: maximum)
        guard let next = HeartRateZone(rawValue: rawValue + 1) else {
            return localized(.Workout.zoneLimitFrom(rate: low))
        }
        return "\(low)–\(next.lowerLimit(maximum: maximum) - 1)"
    }

    /// "Umiarkowanie, od 129 do 146 ud./min". Below the zones there is no name on the strip, so it is written here.
    func summary(maximum: MaximumHeartRate) -> String {
        let unit = Measure.liveHeartRate.unit
        guard let zone else {
            let top = HeartRateZone.one.lowerLimit(maximum: maximum) - 1
            return localized(.Workout.zoneSummaryBelow(title: title, effort: effort, rate: top, unit: unit))
        }
        let effort = Wording.capitalized(effort)
        let low = zone.lowerLimit(maximum: maximum)
        guard let next = HeartRateZone(rawValue: rawValue + 1) else {
            return localized(.Workout.zoneSummaryFrom(effort: effort, rate: low, unit: unit))
        }
        let high = next.lowerLimit(maximum: maximum) - 1
        return localized(.Workout.zoneSummaryRange(effort: effort, low: low, high: high, unit: unit))
    }

    func seconds(in times: ZoneTimes) -> Int { zone.map(times.seconds(in:)) ?? times.secondsBelowZones }
}
