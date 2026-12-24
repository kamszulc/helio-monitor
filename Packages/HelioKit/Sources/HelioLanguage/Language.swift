import Foundation

/// A language the app speaks, with the locale that writes its dates and numbers.
public struct Language: Equatable, Sendable {
    public let locale: Locale

    public init(locale: Locale) { self.locale = locale }

    public static let polish = Language(locale: Locale(identifier: "pl_PL"))
    /// American English. A phone in English keeps its own region, see `phone`.
    public static let english = Language(locale: Locale(identifier: "en_US"))

    /// The one the system chose for the app: from the languages of the phone or from the app's own setting, and
    /// English when the app speaks none of them. In English the region of the phone decides how dates and numbers
    /// look: "8:41 PM" or "20:41".
    public static let phone: Language = {
        if Bundle.main.preferredLocalizations.first?.hasPrefix("pl") == true { return .polish }
        return Locale.current.language.languageCode == .english ? Language(locale: .current) : .english
    }()

    /// What `localized` uses. Tests change it with `Language.$current.withValue(.english)` or the trait
    /// `.language(.english)`; nothing else does.
    @TaskLocal public static var current = phone
}

/// The text of a string catalog in the current language: `localized(.Common.noData)`.
public func localized(_ resource: LocalizedStringResource) -> String {
    var resource = resource
    resource.locale = Language.current.locale
    return String(localized: resource)
}
