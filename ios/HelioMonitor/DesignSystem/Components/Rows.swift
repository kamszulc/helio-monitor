import SwiftUI

/// A symbol and a sentence, for short lists of facts or things to prepare.
struct FactRow: View {
    let symbol: String
    let text: String
    let tint: ColorToken
    @ScaledMetric(relativeTo: .body) private var symbolWidth = DS.Size.symbol
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ text: String, symbol: String, tint: ColorToken = DS.Palette.textSecondary) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        // Next to the symbol, the largest sizes would leave the sentence half of the width.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Spacing.m))
        layout {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(minWidth: symbolWidth)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(DS.Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Typography.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Name and value of a list row; the value goes below when they do not fit in one line.
struct ValueRow: View {
    let title: String
    let value: String?
    /// Outside of system lists, which draw their own.
    var hasChevron = false
    /// Only for what deletes.
    var titleTint = DS.Palette.text

    init(_ title: String, value: String? = nil, hasChevron: Bool = false, titleTint: ColorToken = DS.Palette.text) {
        self.titleTint = titleTint
        self.title = title
        self.value = value
        self.hasChevron = hasChevron
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.m) {
                Text(title).foregroundStyle(titleTint)
                Spacer(minLength: 0)
                if let value { Text(value).foregroundStyle(DS.Palette.textSecondary) }
                if hasChevron { Chevron() }
            }
            .lineLimit(1)
            HStack(spacing: DS.Spacing.m) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text(title).foregroundStyle(titleTint)
                    if let value { Text(value).foregroundStyle(DS.Palette.textSecondary) }
                }
                if hasChevron {
                    Spacer(minLength: 0)
                    Chevron()
                }
            }
        }
        .font(DS.Typography.body)
        .accessibilityElement(children: .combine)
    }
}

extension Text {
    /// Explanation under a group of a list.
    func footnote() -> some View {
        font(DS.Typography.caption).foregroundStyle(DS.Palette.textSecondary)
    }

    /// Explanation at the top of a screen.
    func lead() -> some View {
        font(DS.Typography.body)
            .foregroundStyle(DS.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// When the data was read. Belongs under the large title, but there it is cut to one line, so at the largest text
/// sizes it opens the content of the screen instead.
struct FreshnessLine: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ text: String) { self.text = text }

    var body: some View {
        if typeSize.isAccessibilitySize {
            Text(text).footnote()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        SyncStatus()
    }
}

private struct FreshnessSubtitle: ViewModifier {
    let text: String
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.navigationSubtitle(typeSize.isAccessibilitySize ? "" : text)
    }
}

extension View {
    /// Goes with a `FreshnessLine` at the top of the content.
    func freshness(_ text: String) -> some View { modifier(FreshnessSubtitle(text: text)) }

    /// Settings-shaped screens: system groups on the app's surfaces.
    func groupedStyle() -> some View {
        listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DS.Palette.background)
    }

    func groupedRow() -> some View {
        listRowBackground(DS.Palette.surface.color).listRowSeparatorTint(DS.Palette.line.color)
    }
}
