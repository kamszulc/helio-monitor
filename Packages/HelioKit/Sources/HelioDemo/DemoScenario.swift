import HelioLanguage

/// The situations every screen has to handle. Raw values are launch arguments: `-dane dobra-noc`.
public enum DemoScenario: String, CaseIterable, Identifiable, Sendable {
    case goodNight = "dobra-noc"
    case weakNight = "slaba-noc"
    /// The strap was put on this morning: no night yet.
    case firstDay = "pierwszy-dzien"
    /// Nights, but too few for a recovery score.
    case fiveNights = "piec-nocy"
    /// A long history, but last night has no HRV or temperature, and the strap was off all day yesterday.
    case missingData = "braki"
    /// About two years, with more than two months without the strap a year ago.
    case twoYears = "dwa-lata"
    /// Nothing was read for three days, and the strap is out of reach.
    case staleSync = "dawno-bez-synchronizacji"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .goodNight: localized(.DemoData.scenarioGoodNight)
        case .weakNight: localized(.DemoData.scenarioWeakNight)
        case .firstDay: localized(.DemoData.scenarioFirstDay)
        case .fiveNights: localized(.DemoData.scenarioFiveNights)
        case .missingData: localized(.DemoData.scenarioMissingData)
        case .twoYears: localized(.DemoData.scenarioTwoYears)
        case .staleSync: localized(.DemoData.scenarioStaleSync)
        }
    }

    var hasLongHistory: Bool { self != .firstDay && self != .fiveNights }
}
