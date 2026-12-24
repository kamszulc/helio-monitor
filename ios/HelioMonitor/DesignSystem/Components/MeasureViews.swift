import HelioLanguage
import SwiftUI

/// Symbol and name in the colour of a measure, at the top of its card.
struct SymbolLabel: View {
    let title: String
    let symbol: String
    let tint: ColorToken
    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth = DS.Size.symbol
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side, the largest sizes would leave the name too little room and break it inside a word.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.xs))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.xs))
        layout {
            // Symbols differ in height; the text line sets the height so neighbours stay level.
            Text(verbatim: " ")
                .frame(width: symbolWidth)
                .overlay(alignment: .leading) { Image(systemName: symbol) }
                .accessibilityHidden(true)
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Typography.cardTitle)
        .foregroundStyle(tint)
    }
}

struct MeasureLabel: View {
    let measure: Measure

    var body: some View { SymbolLabel(title: measure.title, symbol: measure.symbol, tint: measure.tint) }
}

/// Says that a tap opens something.
struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(DS.Typography.chevron)
            .foregroundStyle(DS.Palette.textSecondary)
            .accessibilityHidden(true)
    }
}

/// Number with small units, or `MissingValue`.
struct MeasureValue: View {
    let reading: MeasureReading?
    var font = DS.Typography.value
    var unitFont = DS.Typography.unit
    var unitTint = DS.Palette.textSecondary
    var missingFont = DS.Typography.headline

    var body: some View {
        if let reading {
            // Hours go above minutes when they do not fit next to each other.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) { parts(reading) }.lineLimit(1)
                VStack(alignment: .leading, spacing: 0) { parts(reading) }.lineLimit(1)
            }
        } else {
            MissingValue(font: missingFont)
        }
    }

    private func parts(_ reading: MeasureReading) -> some View {
        ForEach(Array(reading.parts.enumerated()), id: \.offset) { _, part in
            // "62%" is written without a space.
            HStack(alignment: .firstTextBaseline, spacing: part.unit == "%" ? 0 : DS.Spacing.xs) {
                Text(part.number)
                    .font(font)
                    .foregroundStyle(DS.Palette.text)
                    .contentTransition(.numericText())
                if !part.unit.isEmpty {
                    Text(part.unit).font(unitFont).foregroundStyle(unitTint)
                }
            }
        }
    }
}

/// Row of a card: the measure and its norm in words on the left, the value on the right. Opens details.
struct MeasureRow: View {
    let measure: Measure
    let reading: MeasureReading?
    /// The norm in words, for a day without a value.
    var usual: String?
    @Environment(StrapModel.self) private var strap: StrapModel?
    @ScaledMetric(relativeTo: .callout) private var symbolWidth = DS.Size.symbol
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    // Next to the symbol: beside the name it would break a long word.
                    HStack {
                        symbol
                        Spacer()
                        Chevron()
                    }
                    name
                    MeasureValue(reading: reading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                symbol
                // Exactly the room left: a wrapped text can round itself up to a little more.
                name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                MeasureValue(reading: reading).fixedSize()
                Chevron()
            }
        }
        .padding(.vertical, DS.Spacing.m)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            measure.accessibilityText(
                for: reading, usual: usual, missing: strap.missing(localized(.Common.noDataInline))))
    }

    private var symbol: some View {
        Image(systemName: measure.symbol)
            .font(DS.Typography.headline)
            .foregroundStyle(measure.tint)
            .frame(width: symbolWidth)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(measure.title).font(DS.Typography.row).foregroundStyle(DS.Palette.text)
            Text(Wording.capitalized(reading?.footnote ?? usual ?? localized(.Common.normUnknown))).footnote()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Small card for the background measures.
struct MeasureTile: View {
    let measure: Measure
    let reading: MeasureReading?
    /// The norm in words, for a day without a value.
    var usual: String?
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(measure.shortTitle).footnote()
            MeasureValue(reading: reading, missingFont: DS.Typography.cardTitle)
            if let footnote = reading == nil ? usual : reading?.footnote {
                Text(Wording.capitalized(footnote)).footnote()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(DS.Spacing.m)
        // Exactly a third of the row: a wrapped text can round itself up to a little more.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Palette.surface, in: .rect(cornerRadius: DS.Radius.card))
        .contentShape(.rect(cornerRadius: DS.Radius.card))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            measure.accessibilityText(
                for: reading, usual: usual, missing: strap.missing(localized(.Common.noDataInline))))
    }
}
