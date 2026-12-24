/// How far the nightly signals are from the user's own usual values (unstrap `calculations.md` §6). It compares
/// nights with each other and says nothing about the cause.
public enum SignalState: String, Codable, Sendable {
    case usual
    /// Something is off, too little to act on.
    case watch
    /// Clearly off: limits the recovery score.
    case alert
}

/// Goes through the nights in order, because each one is judged against the usual ones before it.
struct SignalWatch {
    enum Rules {
        static let baselineNights = 28
        /// The days just before a night stay out of its baseline: a change can build up slowly.
        static let skippedDays = 5
        static let minimumHeartRateNights = 14
        static let spreads = 2.0
        static let heartRateFlag = 4.0
        static let heartRateWatch = 3.0
        static let temperatureFlag = 0.5
        static let breathingFlag = 2.0
        static let breathingAlert = 3.0
        static let repeatDays = 7
        static let repeatFlags = 3
        static let quietNightsToEnd = 2
        /// One night without data is bridged, two start everything over.
        static let longestStep = 2
    }

    /// Only nights that could be judged: valid ones with 14 usual nights behind them.
    let states: [DayNumber: SignalState]

    /// `nights` holds one night per day, in any order.
    init(nights: [Night]) {
        var states: [DayNumber: SignalState] = [:]
        var usual: [Night] = []
        var run = Run()
        for night in nights.filter(\.isValid).sorted(by: { $0.day < $1.day }) {
            let state = Flags(night, history: usual).map { run.next($0, on: night.day) }
            states[night.day] = state
            if state == nil || state == .usual { usual.append(night) }
        }
        self.states = states
    }

    private struct Flags {
        let heartRate: Bool
        let heartRateWatch: Bool
        let temperature: Bool
        let breathing: Bool
        let breathingAlert: Bool
        let lowHRV: Bool

        var families: Int { [heartRate, temperature, breathing].count { $0 } }

        /// Nil without enough earlier nights to compare with.
        init?(_ night: Night, history: [Night]) {
            let window = history.filter {
                $0.day < night.day - Rules.skippedDays && $0.day >= night.day - Baseline.nights
            }.suffix(Rules.baselineNights)
            func baseline(_ signal: NightSignal) -> Baseline? {
                Baseline(window.compactMap(signal.value(of:)), minimumSpread: signal.minimumSpread)
            }
            func rise(_ signal: NightSignal, atLeast minimum: Double) -> Bool {
                guard let value = signal.value(of: night), let baseline = baseline(signal) else { return false }
                return value - baseline.center >= minimum && baseline.zScore(value) >= Rules.spreads
            }
            guard let usual = baseline(.sleepHeartRate), usual.count >= Rules.minimumHeartRateNights,
                let value = NightSignal.sleepHeartRate.value(of: night)
            else { return nil }
            heartRate = rise(.sleepHeartRate, atLeast: Rules.heartRateFlag)
            heartRateWatch = value - usual.center >= Rules.heartRateWatch
            temperature = rise(.skinTemperature, atLeast: Rules.temperatureFlag)
            breathing = rise(.breathingRate, atLeast: Rules.breathingFlag)
            breathingAlert = rise(.breathingRate, atLeast: Rules.breathingAlert)
            if let hrv = NightSignal.hrv.value(of: night), let usualHRV = baseline(.hrv) {
                lowHRV = usualHRV.zScore(hrv) <= -Rules.spreads
            } else {
                lowHRV = false
            }
        }
    }

    private struct Run {
        var lastDay: DayNumber?
        var heartRateFlagged = false
        var flaggedDays: [DayNumber] = []
        var isAlert = false
        var quietNights = 0

        mutating func next(_ flags: Flags, on day: DayNumber) -> SignalState {
            if let lastDay, day > lastDay + Rules.longestStep { self = Run() }
            let isFlagged = flags.families > 0
            if isFlagged { flaggedDays.append(day) }
            flaggedDays.removeAll { $0 <= day - Rules.repeatDays }
            quietNights = isFlagged ? 0 : quietNights + 1

            if flags.heartRate && heartRateFlagged || flags.families >= 2 || flags.breathingAlert
                || isFlagged && flaggedDays.count >= Rules.repeatFlags
            {
                isAlert = true
            } else if quietNights >= Rules.quietNightsToEnd {
                isAlert = false
            }
            heartRateFlagged = flags.heartRate
            lastDay = day

            if isAlert { return .alert }
            return isFlagged || flags.heartRateWatch && flags.lowHRV ? .watch : .usual
        }
    }
}
