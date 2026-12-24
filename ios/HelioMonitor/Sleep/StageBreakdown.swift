import HelioLanguage
import HelioProtocol

/// How the time asleep splits into stages. The stages and the time without one always add up to `asleep`; when what
/// the strap says cannot be made to, there are no stages rather than wrong ones.
struct StageBreakdown: Equatable {
    struct Part: Equatable {
        let kind: SleepStage.Kind
        /// Nil when the strap does not tell this stage apart.
        let minutes: Int?
    }

    static let sleepKinds: [SleepStage.Kind] = [.rem, .light, .deep]

    let asleep: Int
    /// In the order of `sleepKinds`, or empty.
    let parts: [Part]
    /// Counted as sleep, but the strap named no stage.
    let withoutStage: Int
    let awake: Int?
    /// Part of the night that is neither sleep nor waking: a break in the data.
    let unrecorded: Int

    /// - Parameter asleep: The time asleep shown on the screen.
    init(_ sleep: SleepRecord.MainSleep, asleep: Int) {
        self.asleep = asleep
        let timeline = Dictionary(grouping: sleep.stages, by: \.kind)
            .mapValues { stages in stages.reduce(0) { $0 + $1.end - $1.start } / 60 }

        let totals = [sleep.remMinutes, sleep.lightMinutes, sleep.deepMinutes]
        let drawn = Self.sleepKinds.map { kind in
            timeline[kind] ?? (kind == .rem && sleep.remMinutes == nil ? nil : 0)
        }
        // Totals without REM miss a part of the sleep that the timeline may still have.
        let sources = totals.contains(nil) ? [drawn, totals] : [totals, drawn]
        let minutes = sources.first { source in
            let sum = source.compactMap(\.self).reduce(0, +)
            return sum > 0 && sum <= asleep
        }
        parts = minutes.map { zip(Self.sleepKinds, $0).map(Part.init) } ?? []
        withoutStage = minutes.map { asleep - $0.compactMap(\.self).reduce(0, +) } ?? 0
        awake = sleep.awakeMinutes ?? (sleep.stages.isEmpty ? nil : timeline[.awake] ?? 0)
        unrecorded = awake.map { max(0, (sleep.end - sleep.start) / 60 - asleep - $0) } ?? 0
    }

    /// Percent of the night, asleep and awake.
    func share(_ minutes: Int) -> Int? {
        let whole = asleep + (awake ?? 0)
        return whole > 0 ? Int((Double(minutes) / Double(whole) * 100).rounded()) : nil
    }

    var knowsREM: Bool { parts.contains { $0.kind == .rem && $0.minutes != nil } }
}

extension SleepStage.Kind {
    var title: String {
        switch self {
        case .awake: localized(.Sleep.stageAwake)
        case .rem: "REM"
        case .light: localized(.Sleep.stageLight)
        case .deep: localized(.Sleep.stageDeep)
        }
    }
}
