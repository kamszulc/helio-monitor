import HelioLanguage

/// Who the user trained with, as they marked it. Raw values are stored in the database.
///
/// A workout without a mark has none of these: nobody knows, which is not the same as `alone`.
public enum WorkoutCompany: String, CaseIterable, Codable, Sendable {
    /// The one person the user can give a name to, see `HelioDatabase.partnerName()`.
    case partner
    case alone

    /// Without the name the user gave. Exported files have this one.
    public var title: String {
        switch self {
        case .partner: localized(.Workouts.companyPartner)
        case .alone: localized(.Workouts.companyAlone)
        }
    }
}
