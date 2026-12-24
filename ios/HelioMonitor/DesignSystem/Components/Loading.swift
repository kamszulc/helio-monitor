import HelioLanguage
import SwiftUI

// The one place that decides what stands where something is not there: data that can still arrive is shown as
// loading, and only then as missing. `StrapModel.isAwaitingData` says which of the two it is; "loading from the
// database" stays with the screen that reads it.

@MainActor extension Optional where Wrapped == StrapModel {
    /// False without a strap, as in a preview of one component.
    var isAwaitingData: Bool { self?.isAwaitingData ?? false }

    /// Words for a value that is not there, also for VoiceOver.
    func missing(_ otherwise: String = localized(.Common.noData)) -> String {
        isAwaitingData ? LoadingText.spoken : otherwise
    }
}

/// Stands where a value will appear. Breathes slowly; still with Reduce Motion.
struct LoadingText: View {
    static var spoken: String { localized(.Common.loadingData) }

    var title = localized(.Common.loading)
    var spoken = LoadingText.spoken
    var font = DS.Typography.headline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                text
            } else {
                text.phaseAnimator([1, DS.Opacity.context]) { view, opacity in
                    view.opacity(opacity)
                } animation: { _ in
                    DS.Motion.breathe
                }
            }
        }
        .accessibilityLabel(spoken)
    }

    private var text: some View {
        Text(title)
            .font(font)
            .foregroundStyle(DS.Palette.textSecondary)
    }
}

/// A value that is not there: loading while it can still arrive, "Brak danych" after that.
struct MissingValue: View {
    var font = DS.Typography.headline
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        if strap.isAwaitingData {
            LoadingText(font: font)
        } else {
            Text(localized(.Common.noData))
                .font(font)
                .foregroundStyle(DS.Palette.textSecondary)
        }
    }
}

/// `EmptyState` for what a sync can still fill: until it ends it says that the data is on its way.
struct SyncAwareEmptyState: View {
    let title: String
    let message: String
    let symbol: String
    var loadingTitle = localized(.Common.loadingData)
    var actionTitle: String?
    var action: () -> Void = {}
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        if strap.isAwaitingData {
            EmptyState(
                title: loadingTitle, message: localized(.Common.loadingMessage),
                symbol: "arrow.triangle.2.circlepath", isLoading: true)
        } else {
            EmptyState(title: title, message: message, symbol: symbol, actionTitle: actionTitle, action: action)
        }
    }
}

/// The running sync with its progress, at the top of a tab.
struct SyncStatus: View {
    @Environment(StrapModel.self) private var strap: StrapModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let strap, strap.isAwaitingData, let activity = strap.activity {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(activity).footnote()
                    .fixedSize(horizontal: false, vertical: true)
                // Only a running sync has a progress; connecting does not, and nothing pretends to.
                if strap.isSyncing {
                    ProgressView(value: strap.progress)
                        .tint(DS.Palette.text.color)
                        .animation(reduceMotion ? nil : DS.Motion.change, value: strap.progress)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(activity)
            .accessibilityValue(strap.isSyncing ? Wording.percent(Int(strap.progress * 100)) : "")
        }
    }
}
