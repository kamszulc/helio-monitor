import SwiftUI

extension View {
    func cardSurface() -> some View {
        padding(DS.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.Palette.surface, in: .rect(cornerRadius: DS.Radius.card))
            .contentShape(.rect(cornerRadius: DS.Radius.card))
    }
}

/// One card with a line between its rows.
struct RowsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Rectangle().fill(DS.Palette.line).frame(height: DS.Size.hairline)
                    }
                    row
                }
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Palette.surface, in: .rect(cornerRadius: DS.Radius.card))
    }
}

/// Heading of a group of cards.
struct GroupHeading: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(DS.Typography.headline)
            .foregroundStyle(DS.Palette.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, DS.Spacing.s)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A heading and the cards that belong to it, with an explanation under them.
struct CardGroup<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            GroupHeading(title)
            content
            if let note { CardNote(note) }
        }
        .padding(.top, DS.Spacing.m)
    }
}

/// Explanation on the background, level with the text inside the cards.
struct CardNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).footnote()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DS.Spacing.l)
    }
}

/// Bars that grow to their height once, when the screen opens.
struct Growing: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGrown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(y: isGrown || reduceMotion ? 1 : 0.1, anchor: .bottom)
            .onAppear { withAnimation(reduceMotion ? nil : DS.Motion.grow) { isGrown = true } }
    }
}

/// Middle of the name, also when the detail and the value stand under it.
private enum RowName: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
}

extension VerticalAlignment {
    fileprivate static let rowName = VerticalAlignment(RowName.self)
}

/// Row of a legend that is also a list: a dot in the colour of the chart, a name, a detail and a value.
struct SwatchRow: View {
    /// Nil for what the chart leaves out.
    let tint: ColorToken?
    let title: String
    let detail: String?
    let value: String
    var isMissing = false
    var isCurrent = false
    /// The detail stands next to the value, or else next to the name.
    var alignsDetailWithValue = false
    /// For many rows that are read at a glance.
    var isDense = false

    var body: some View {
        HStack(alignment: .rowName, spacing: DS.Spacing.m) {
            Circle()
                .fill(tint?.color ?? .clear)
                .stroke(tint?.color ?? DS.Palette.textSecondary.color, lineWidth: DS.Size.hairline)
                .frame(width: DS.Size.dot, height: DS.Size.dot)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.m) {
                    name
                    if alignsDetailWithValue { Spacer(minLength: 0) }
                    details
                    if !alignsDetailWithValue { Spacer(minLength: 0) }
                    number
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 0) {
                    name
                    details
                    number
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(DS.Typography.rowText)
        .monospacedDigit()
        .padding(.vertical, isDense ? DS.Spacing.s : DS.Spacing.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, value, detail].compactMap(\.self).joined(separator: ", "))
    }

    private var name: some View {
        Text(title).fontWeight(isCurrent ? .semibold : nil).foregroundStyle(DS.Palette.text)
            .alignmentGuide(.rowName) { $0[VerticalAlignment.center] }
    }

    @ViewBuilder private var details: some View {
        if let detail { Text(detail).font(DS.Typography.label).foregroundStyle(DS.Palette.textSecondary) }
    }

    private var number: some View {
        Text(value)
            .fontWeight(.semibold)
            .foregroundStyle(isMissing ? DS.Palette.textSecondary : DS.Palette.text)
            .contentTransition(.numericText())
    }
}
