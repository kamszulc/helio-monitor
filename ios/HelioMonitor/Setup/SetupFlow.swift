import HelioLanguage
import HelioProtocol
import SwiftUI

enum SetupStep: Int, Hashable, CaseIterable {
    case key = 1
    case strap, profile, sync

    var subtitle: String { localized(.Setup.step(step: rawValue, total: Self.allCases.count)) }

    #if DEBUG
        /// `-krok klucz|opaska|profil|synchronizacja|gotowe`, only together with `-opaska`.
        static var launchName: String? { UserDefaults.standard.string(forKey: "krok") }
        static var fromLaunch: SetupStep? {
            launchName.flatMap { ["klucz": key, "opaska": strap, "profil": profile, "synchronizacja": sync][$0] }
        }
    #endif
}

/// The first launch: key, strap, profile, first sync. The key is saved when the user connects and the sync starts
/// right after that, so after closing the app the setup goes on from the first missing step.
struct SetupFlow: View {
    let showDemo: () -> Void
    let finish: () -> Void
    @Environment(StrapModel.self) private var strap
    @State private var path: [SetupStep] = []
    /// Typed, but not saved yet: saving it makes iOS ask about Bluetooth, which the next step explains first.
    @State private var newKey: AuthKey?

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeStep(
                hasKey: strap.hasKey, start: { path = strap.hasKey ? [.key, .strap] : [.key] }, showDemo: showDemo
            )
            .navigationDestination(for: SetupStep.self) { step in
                Group {
                    switch step {
                    case .key: KeyStep(newKey: $newKey) { path.append(.strap) }
                    case .strap: StrapStep(newKey: $newKey, enterKey: enterKey) { path.append(.profile) }
                    case .profile: ProfileStep { path.append(.sync) }
                    case .sync: FirstSyncStep(enterKey: enterKey, finish: finish)
                    }
                }
                .navigationSubtitle(step.subtitle)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .tint(DS.Palette.text.color)
        #if DEBUG
            .onAppear {
                guard StrapRehearsal.Scenario.fromLaunch != nil, let step = SetupStep.fromLaunch else { return }
                if step == .strap { newKey = try? AuthKey(bytes: Array(repeating: 1, count: AuthKey.byteCount)) }
                path = SetupStep.allCases.filter { $0.rawValue <= step.rawValue }
            }
        #endif
    }

    /// Back to the key, without the one the strap refused.
    private func enterKey() {
        Task {
            await strap.removeKey()
            path = [.key]
        }
    }
}

/// Text and controls of a step, scrolling over the actions at the bottom.
struct StepScreen<Content: View, Actions: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.l, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.screen)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(DS.Palette.background)
        .navigationTitle(title)
        .bottomActions(actions)
    }
}
