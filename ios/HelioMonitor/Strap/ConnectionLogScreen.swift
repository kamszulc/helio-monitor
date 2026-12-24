import HelioBLE
import HelioLanguage
import SwiftUI

/// Steps and errors of the connection, newest first. It holds no key and no measurements.
struct ConnectionLogScreen: View {
    @Environment(StrapModel.self) private var strap
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let entries = strap.log.entries
            List {
                if entries.isEmpty {
                    EmptyState(
                        title: localized(.Strap.logEmptyTitle), message: localized(.Strap.logEmptyMessage),
                        symbol: "text.alignleft", tint: DS.Palette.groupLog
                    )
                    .listRowInsets(EdgeInsets())
                    .groupedRow()
                } else {
                    Section {
                        ForEach(Array(entries.enumerated().reversed()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                                Text(Wording.logTime(entry.date))
                                    .font(DS.Typography.caption.monospacedDigit())
                                    .foregroundStyle(DS.Palette.textSecondary)
                                Text(entry.text)
                                    .font(DS.Typography.label)
                                    .foregroundStyle(DS.Palette.text)
                                    .environment(\.locale, Locale(identifier: "en"))
                            }
                            .accessibilityElement(children: .combine)
                        }
                        .groupedRow()
                    } header: {
                        // Stacked at the largest sizes, where the sentence needs the whole width.
                        let layout =
                            typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
                            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
                        layout {
                            SymbolTile(symbol: "text.alignleft", tint: DS.Palette.groupLog)
                            Text(localized(.Strap.logNote))
                                .footnote()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .textCase(nil)
                    }
                }
            }
            .groupedStyle()
            .toolbar {
                if !entries.isEmpty {
                    ShareLink(item: Self.text(entries)) {
                        Label(localized(.Strap.logShare), systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle(localized(.Strap.logTitle))
        .navigationBarTitleDisplayMode(.inline)
    }

    static func text(_ entries: [ConnectionLog.Entry]) -> String {
        entries.map { "\($0.date.formatted(.iso8601)) \($0.text)" }.joined(separator: "\n")
    }
}
