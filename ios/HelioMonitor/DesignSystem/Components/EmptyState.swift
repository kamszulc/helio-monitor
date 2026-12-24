import SwiftUI

/// Says what is missing and what to do about it.
struct EmptyState: View {
    let title: String
    let message: String
    let symbol: String
    var actionTitle: String?
    var action: () -> Void = {}
    /// The symbol pulses; the system keeps it still with Reduce Motion.
    var isLoading = false
    var tint = DS.Palette.text
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            heading
                .font(DS.Typography.headline)
                .foregroundStyle(DS.Palette.text)
            Text(message)
                .font(DS.Typography.body)
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                Button(actionTitle, action: action).buttonStyle(PrimaryButtonStyle())
            }
        }
        .cardSurface()
    }

    /// Next to the symbol, the largest sizes would break the title inside a word.
    @ViewBuilder private var heading: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: isLoading)
                    .accessibilityHidden(true)
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint).symbolEffect(.pulse, isActive: isLoading)
            }
        }
    }
}
