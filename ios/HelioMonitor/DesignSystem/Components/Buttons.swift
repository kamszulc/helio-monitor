import SwiftUI

/// The one main action of a screen or panel.
struct PrimaryButtonStyle: ButtonStyle {
    /// Takes the whole width, for actions at the bottom of a screen.
    var isWide = false
    /// As high as a wide one next to it.
    var isTall = false
    var fill = DS.Palette.text
    @Environment(\.isEnabled) private var isEnabled

    private var label: ColorToken { fill == DS.Palette.surfaceRaised ? DS.Palette.text : DS.Palette.background }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Typography.headline)
            // Larger, one long word would no longer fit in the button.
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? label : DS.Palette.textSecondary)
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.vertical, isWide || isTall ? DS.Spacing.l : DS.Spacing.s)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: DS.Size.touch)
            .background(isEnabled ? fill : DS.Palette.surfaceRaised, in: .capsule)
            .contentShape(.capsule)
            .pressFeedback(configuration.isPressed)
    }
}

/// Anything next to the main action: plain text under it, or a quiet capsule inside the content of a screen.
struct SecondaryButtonStyle: ButtonStyle {
    var isWide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Typography.label)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? DS.Palette.text : DS.Palette.textSecondary)
            .padding(.horizontal, DS.Spacing.l)
            .padding(.vertical, DS.Spacing.s)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: DS.Size.touch)
            .background(isWide ? AnyShapeStyle(.clear) : AnyShapeStyle(DS.Palette.surfaceRaised), in: .capsule)
            .contentShape(.capsule)
            .pressFeedback(configuration.isPressed)
    }
}

/// A round step to the day or night before or after.
struct StepButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    static func previous(_ title: String, action: @escaping () -> Void) -> StepButton {
        StepButton(title: title, symbol: "chevron.left", action: action)
    }

    static func next(_ title: String, action: @escaping () -> Void) -> StepButton {
        StepButton(title: title, symbol: "chevron.right", action: action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(DS.Typography.label)
                // Larger, the arrow would leave its circle.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(DS.Palette.text)
                .opacity(isEnabled ? 1 : DS.Opacity.disabled)
                .frame(minWidth: DS.Size.touch, minHeight: DS.Size.touch)
                .background(DS.Palette.surfaceRaised, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
    }
}

/// Press feedback shared by everything that opens details.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pressFeedback(configuration.isPressed)
    }
}

private struct PressFeedback: ViewModifier {
    let isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isPressed ? DS.Opacity.pressed : 1)
            .animation(reduceMotion ? nil : DS.Motion.press, value: isPressed)
    }
}

/// Text of a button that is waiting for something.
struct BusyLabel: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            ProgressView().tint(DS.Palette.textSecondary.color)
            Text(title)
        }
    }
}

extension View {
    fileprivate func pressFeedback(_ isPressed: Bool) -> some View { modifier(PressFeedback(isPressed: isPressed)) }

    /// Main actions that stay in reach at the bottom of a screen, above the keyboard.
    func bottomActions(@ViewBuilder _ actions: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: DS.Spacing.xs) { actions() }
                // Larger ones would cover half of what they are about.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .padding(.horizontal, DS.Spacing.screen)
                .padding(.vertical, DS.Spacing.s)
                .frame(maxWidth: .infinity)
                .background(DS.Palette.background)
                // What scrolls under the actions fades out instead of being cut in the middle of a line.
                .background(alignment: .top) {
                    LinearGradient(
                        colors: [DS.Palette.background.color.opacity(0), DS.Palette.background.color],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: DS.Spacing.xl)
                    .offset(y: -DS.Spacing.xl)
                    .allowsHitTesting(false)
                }
        }
    }
}
