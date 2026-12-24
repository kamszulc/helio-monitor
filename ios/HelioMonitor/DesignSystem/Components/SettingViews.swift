import SwiftUI

/// A black symbol on a square of the colour of its group.
struct SymbolTile: View {
    let symbol: String
    let tint: ColorToken
    @ScaledMetric(relativeTo: .body) private var size = DS.Size.tile

    var body: some View {
        let side = min(size, DS.Size.tileMax)
        Image(systemName: symbol)
            .font(DS.Typography.kindSymbol(side * DS.Size.tileSymbolShare))
            .foregroundStyle(DS.Palette.background)
            .frame(width: side, height: side)
            .background(tint, in: .rect(cornerRadius: DS.Radius.tile))
            .accessibilityHidden(true)
    }
}

/// `ValueRow` with the symbol of what it opens or does.
struct SettingRow: View {
    let title: String
    let symbol: String
    let tint: ColorToken
    var value: String?
    var titleTint: ColorToken
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        _ title: String, symbol: String, tint: ColorToken, value: String? = nil,
        titleTint: ColorToken = DS.Palette.text
    ) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.value = value
        self.titleTint = titleTint
    }

    var body: some View {
        // Next to the symbol, the largest sizes would break the title inside a word.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
        layout {
            SymbolTile(symbol: symbol, tint: tint)
            ValueRow(title, value: value, titleTint: titleTint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
