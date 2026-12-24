import UIKit

/// Only for what SwiftUI has no place for: iOS also launches the app in the background, without any scene.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        NotificationCenter.default.addObserver(
            self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil)
        StrapService.shared.start()
        restoreWorkout()
        startPlaces()
        return true
    }

    /// The first unlock after the phone was turned on makes the key and the database readable.
    /// Comes with every later unlock too.
    @objc private func unlocked() {
        StrapService.shared.resume()
        restoreWorkout()
        startPlaces()
    }

    /// iOS also launches the app for a visit, which it hands over once someone listens.
    private func startPlaces() {
        Task { await PlacesModel.shared.start() }
    }

    /// A workout the app was ended in goes on, also without any screen.
    private func restoreWorkout() {
        Task { await WorkoutRecorder.shared.restore() }
    }
}
