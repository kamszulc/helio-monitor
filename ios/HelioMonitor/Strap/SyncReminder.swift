import Foundation
import HelioLanguage
import HelioProtocol
import HelioStore
import UserNotifications

/// The part of `UNUserNotificationCenter` that `SyncReminder` needs.
@MainActor protocol NotificationScheduling {
    func requestPermission() async throws -> Bool
    func schedule(id: String, title: String, body: String, after interval: TimeInterval) async throws
    func cancel(id: String)
}

/// A local notification for when some data was not read for 30 hours, before the strap overwrites it.
///
/// After every sync it is scheduled anew, 30 hours ahead. So it also comes when the app was closed with a swipe and
/// cannot run at all.
@MainActor struct SyncReminder {
    /// The strap keeps some data for only about 3 days, which leaves enough time to act.
    nonisolated static let delay: TimeInterval = 30 * 3600
    /// Why to sync every day. Measured on a real strap, see docs/en/ARCHITECTURE.md.
    nonisolated static var retention: String { localized(.Strap.reminderRetention) }
    static let id = "sync-reminder"

    var notifications: any NotificationScheduling = SystemNotifications()
    var defaults = UserDefaults.standard
    var now: () -> Date = { .now }

    /// What the strap keeps for only 3-4 days, see docs/en/ARCHITECTURE.md. Types in one group carry the same
    /// samples.
    nonisolated private static let urgentTypes: [[HistoryType]] = [
        [.secondHeartRateV2, .secondHeartRate], [.spo2Single], [.spo2Sleep], [.sleepBreathRate],
    ]
    private static let key = "syncReminderEnabled"
    private static let plannedKey = "syncReminderPlanned"
    private static let shownKey = "syncReminderShown"

    var isEnabled: Bool { defaults.bool(forKey: Self.key) }

    /// Asks for permission the first time. False when the user refused; then the reminder stays off.
    func enable(lastSync: Date?) async throws -> Bool {
        guard try await notifications.requestPermission() else { return false }
        defaults.set(true, forKey: Self.key)
        try await update(lastSync: lastSync)
        return true
    }

    func disable() {
        for key in [Self.key, Self.plannedKey, Self.shownKey] { defaults.removeObject(forKey: key) }
        notifications.cancel(id: Self.id)
    }

    /// When the data that expires quickly was last read to its end: the oldest of its types counts.
    ///
    /// An empty type counts as read. One that was never read does not count: the strap may not offer it or always
    /// refuse it, and a type the strap stopped offering has no date anymore. Without any of them, the activity counts.
    nonisolated static func lastRead(in states: [HistoryType: SyncState]) -> Date? {
        urgentTypes.compactMap { group in group.compactMap { states[$0]?.lastSuccess }.max() }.min()
            ?? states[.activity]?.lastSuccess
    }

    /// Call after every sync. Does nothing while the reminder is off.
    ///
    /// When one type stays unreadable, syncs go on every hour. The reminder then comes at most every 30 hours.
    ///
    /// - Parameter lastSync: See `lastRead(in:)`. Nil: never, so the time runs from now.
    func update(lastSync: Date?) async throws {
        guard isEnabled else { return }
        let now = now()
        if let planned = defaults.object(forKey: Self.plannedKey) as? Date, planned <= now {
            defaults.set(planned, forKey: Self.shownKey)
        }
        let shown = defaults.object(forKey: Self.shownKey) as? Date ?? .distantPast
        // Neither may lie in the future, for example after the phone's clock was set back.
        let start = min(max(lastSync ?? now, shown), now)
        let interval = max(Self.delay - now.timeIntervalSince(start), 60)
        try await notifications.schedule(
            id: Self.id, title: localized(.Strap.reminderTitle),
            body: localized(.Strap.reminderBody(retention: Self.retention)), after: interval)
        defaults.set(now + interval, forKey: Self.plannedKey)
    }
}

struct SystemNotifications: NotificationScheduling {
    func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// Replaces the one with the same `id`.
    func schedule(id: String, title: String, body: String, after interval: TimeInterval) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    func cancel(id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
