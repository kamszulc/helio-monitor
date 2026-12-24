import SwiftUI
import UIKit

/// The system's share sheet. `ShareLink` does not tell when it is done, and then the files have to go.
struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    let finished: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { activity, isCompleted, _, _ in
            // Backing out of one app leaves the sheet open for another.
            if isCompleted || activity == nil { finished() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
