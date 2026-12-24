import HelioLanguage
import SwiftUI
import UIKit

/// What went wrong with the strap and what to do, with a button for problems that need more than another try.
struct StrapProblemView: View {
    let problem: StrapProblem
    /// Nil where the key field is on the same screen.
    var enterKey: (() -> Void)?
    /// Nil where the screen has its own button for another try.
    var retry: (() -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        EmptyState(
            title: problem.title, message: problem.advice, symbol: problem.symbol, actionTitle: actionTitle,
            action: act, tint: DS.Palette.stateAttention
        )
        .onChange(of: problem, initial: true) {
            AccessibilityNotification.Announcement("\(problem.title). \(problem.advice)").post()
        }
    }

    private var actionTitle: String? {
        switch problem.remedy {
        case .openSettings: localized(.Strap.problemOpenSettings)
        case .enterKey where enterKey != nil: localized(.Strap.problemEnterKey)
        case .enterKey, nil: retry == nil ? nil : localized(.Common.actionRetry)
        }
    }

    private func act() {
        switch problem.remedy {
        case .openSettings: if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .enterKey where enterKey != nil: enterKey?()
        case .enterKey, nil: retry?()
        }
    }
}
