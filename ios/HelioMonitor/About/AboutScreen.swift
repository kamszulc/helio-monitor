import HelioLanguage
import SwiftUI

/// Version, what the numbers are and are not, and the licences of the code we use.
struct AboutScreen: View {
    var body: some View {
        List {
            Group {
                Section {
                    SettingRow(
                        localized(.About.version), symbol: "info.circle", tint: DS.Palette.groupPlain, value: version)
                } footer: {
                    Text(localized(.About.network))
                        .footnote()
                }
                Section {
                    FactRow(
                        localized(.About.factEstimates),
                        symbol: "waveform.path.ecg", tint: DS.Palette.groupLog)
                    FactRow(
                        localized(.About.factKinds),
                        symbol: "tag.fill", tint: DS.Palette.groupPlaces)
                    FactRow(
                        localized(.About.factIndependent), symbol: "hand.raised.fill",
                        tint: DS.Palette.groupPlain)
                }
                Section {
                    ForEach(License.allCases) { license in
                        NavigationLink(value: StrapScreen.Destination.license(license)) {
                            SettingRow(license.name, symbol: "doc.text.fill", tint: DS.Palette.groupPlain, value: "MIT")
                        }
                    }
                } header: {
                    Text(localized(.About.licenses))
                } footer: {
                    Text(localized(.About.licensesNote)).footnote()
                }
            }
            .groupedRow()
        }
        .groupedStyle()
        .navigationTitle(localized(.About.title))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return localized(.Common.noData) }
        return (info?["CFBundleVersion"] as? String).map { "\(version) (\($0))" } ?? version
    }
}

/// Code of others in this app. Raw values are parts of the file names.
enum License: String, CaseIterable, Identifiable, Hashable {
    case unstrap, grdb

    var id: String { rawValue }
    var name: String { self == .unstrap ? "unstrap" : "GRDB" }

    /// The licence asks for its whole text to come with the app.
    var text: String? {
        Bundle.main.url(forResource: "license-\(rawValue)", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

struct LicenseScreen: View {
    let license: License

    var body: some View {
        ScrollView {
            Text(license.text ?? localized(.About.licenseUnreadable))
                .lead()
                .textSelection(.enabled)
                .environment(\.locale, Locale(identifier: "en"))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.screen)
        }
        .background(DS.Palette.background)
        .navigationTitle(license.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
