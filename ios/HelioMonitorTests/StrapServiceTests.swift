import Foundation
import HelioBLE
import HelioProtocol
import HelioStore
import Security
import Testing

@testable import HelioMonitor

@MainActor @Suite struct StrapServiceTests {
    private final class FakeNotifications: NotificationScheduling {
        var isAllowed = true
        var questions = 0
        var scheduled: [String: TimeInterval] = [:]

        func requestPermission() async throws -> Bool {
            questions += 1
            return isAllowed
        }
        func schedule(id: String, title: String, body: String, after interval: TimeInterval) async throws {
            scheduled[id] = interval
        }
        func cancel(id: String) { scheduled[id] = nil }
    }

    /// Holds a key, but cannot store another one.
    private struct ReadOnlyKeyStore: KeyStoring {
        let key: AuthKey
        func load() throws -> AuthKey? { key }
        func save(_ key: AuthKey) throws { throw KeychainKeyStore.Failure(status: errSecInteractionNotAllowed) }
        func delete() throws { Issue.record("The old key must stay") }
    }

    private let notifications = FakeNotifications()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let keyStore = KeychainKeyStore(service: "test-\(UUID().uuidString)")

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
    }

    private func service(_ keyStore: any KeyStoring, _ defaults: UserDefaults) throws -> StrapService {
        StrapService(
            keyStore: keyStore, reminder: try reminder(), defaults: defaults, log: ConnectionLog(),
            openDatabase: { try HelioDatabase() })
    }

    private func reminder() throws -> SyncReminder {
        SyncReminder(notifications: notifications, defaults: try defaults(), now: { [now] in now })
    }

    @Test func reminderComesThirtyHoursAfterTheLastSync() async throws {
        let reminder = try reminder()
        // Off by default, and nobody is asked for permission by a sync.
        try await reminder.update(lastSync: now)
        #expect(notifications.scheduled.isEmpty)
        #expect(notifications.questions == 0)

        #expect(try await reminder.enable(lastSync: now - 10 * 3600))
        #expect(notifications.scheduled == [SyncReminder.id: 20 * 3600])
        try await reminder.update(lastSync: now)
        #expect(notifications.scheduled == [SyncReminder.id: 30 * 3600])
        // Never synced, long ago, and a date from the future.
        try await reminder.update(lastSync: nil)
        #expect(notifications.scheduled == [SyncReminder.id: 30 * 3600])
        try await reminder.update(lastSync: now - 50 * 3600)
        #expect(notifications.scheduled == [SyncReminder.id: 60])
        try await reminder.update(lastSync: now + 3600)
        #expect(notifications.scheduled == [SyncReminder.id: 30 * 3600])

        reminder.disable()
        #expect(notifications.scheduled.isEmpty)
        #expect(!reminder.isEnabled)
    }

    @Test func reminderLooksAtTheDataThatExpiresFirst() async throws {
        let database = try HelioDatabase()
        func lastRead() async throws -> Date? { SyncReminder.lastRead(in: try await database.syncStates()) }
        #expect(try await lastRead() == nil)

        // A strap that offers nothing else.
        try await database.markSynced(.activity, at: now)
        #expect(try await lastRead() == now)

        // The heart rate fails since yesterday, everything else is read.
        for type in [HistoryType.secondHeartRateV2, .spo2Sleep, .sleepBreathRate] {
            try await database.markSynced(type, at: now)
        }
        try await database.markSynced(.secondHeartRateV2, at: now - 20 * 3600)
        #expect(try await lastRead() == now - 20 * 3600)
        #expect(try await reminder().enable(lastSync: lastRead()))
        #expect(notifications.scheduled == [SyncReminder.id: 10 * 3600])

        // Its older form carries the same samples. Daily data that stays for weeks does not matter.
        try await database.markSynced(.secondHeartRate, at: now)
        try await database.markSynced(.pai, at: now - 90 * 3600)
        #expect(try await lastRead() == now)
        // Never read: not offered, or refused every time.
        try await database.moveCursor(of: .spo2Single, to: 1)
        #expect(try await lastRead() == now)
    }

    /// Syncs go on every hour while one type cannot be read.
    @Test func reminderDoesNotRepeatWithEverySync() async throws {
        var time = now
        let reminder = SyncReminder(notifications: notifications, defaults: try defaults(), now: { time })
        #expect(try await reminder.enable(lastSync: now - 31 * 3600))
        #expect(notifications.scheduled == [SyncReminder.id: 60])
        time = now + 60 + 3600
        try await reminder.update(lastSync: now - 31 * 3600)
        #expect(notifications.scheduled == [SyncReminder.id: 29 * 3600])
        time += 3600
        try await reminder.update(lastSync: now - 31 * 3600)
        #expect(notifications.scheduled == [SyncReminder.id: 28 * 3600])
        try await reminder.update(lastSync: time)
        #expect(notifications.scheduled == [SyncReminder.id: 30 * 3600])
    }

    @Test func reminderStaysOffWithoutPermission() async throws {
        notifications.isAllowed = false
        let reminder = try reminder()
        #expect(try await !reminder.enable(lastSync: nil))
        #expect(!reminder.isEnabled)
        #expect(notifications.scheduled.isEmpty)
    }

    @Test func keychainKeepsTheKeyForThisDeviceOnly() throws {
        defer { try? keyStore.delete() }
        #expect(try keyStore.load() == nil)
        let first = try AuthKey(bytes: Array(repeating: 1, count: 16))
        let second = try AuthKey(bytes: Array(repeating: 2, count: 16))
        try keyStore.save(first)
        try keyStore.save(second)
        #expect(try keyStore.load() == second)

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: keyStore.service, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        #expect(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
        let attributes = try #require(result as? [CFString: Any])
        #expect(
            attributes[kSecAttrAccessible] as? String
                == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        try keyStore.delete()
        #expect(try keyStore.load() == nil)
    }

    @Test func withoutAKeyNothingStarts() throws {
        var isOpened = false
        let service = StrapService(
            keyStore: keyStore, reminder: try reminder(), defaults: try defaults(), log: ConnectionLog(),
            openDatabase: {
                isOpened = true
                return try HelioDatabase()
            })
        service.start()
        #expect(service.state == .noKey)
        #expect(!isOpened)
    }

    #if targetEnvironment(simulator)
        /// The whole path up to the radio, which the simulator does not have.
        @Test(.timeLimit(.minutes(1))) func stopsWhereTryingAgainMakesNoSense() async throws {
            defer { try? keyStore.delete() }
            let service = StrapService(
                keyStore: keyStore, reminder: try reminder(), defaults: try defaults(), log: ConnectionLog(),
                openDatabase: { try HelioDatabase() })
            try await service.setKey(AuthKey(bytes: Array(repeating: 1, count: 16)))
            #expect(service.state == .running)
            while service.state == .running { try await Task.sleep(for: .milliseconds(20)) }
            #expect(service.state == .failed)
            #expect(service.bluetooth == .unsupported)

            try await service.removeKey()
            #expect(service.state == .noKey)
            #expect(try keyStore.load() == nil)
        }

        /// Zepp needs the strap for a firmware update; neither iOS waking this app nor opening it may take it back.
        @Test(.timeLimit(.minutes(1))) func releasedStrapStaysReleasedUntilTheUserConnects() async throws {
            defer { try? keyStore.delete() }
            let defaults = try defaults()
            let key = try AuthKey(bytes: Array(repeating: 1, count: 16))
            let first = try service(keyStore, defaults)
            try await first.setKey(key)
            await first.release()
            #expect(first.state == .off)
            first.scheduleRefresh()
            await first.refresh()
            first.start()
            #expect(first.state == .off)

            // iOS ended the app and starts it again.
            let second = try service(keyStore, defaults)
            second.start()
            #expect(second.state == .off)
            await second.refresh()
            second.resume()
            #expect(second.state == .off)
            #expect(second.database != nil)

            await second.syncNow()
            #expect(second.state == .running)
            await second.release()
            try await second.setKey(key)
            #expect(second.state == .running)
            await second.stop()

            // The way back is remembered too.
            let third = try service(keyStore, defaults)
            third.start()
            #expect(third.state == .running)
            await third.stop()
        }

        @Test(.timeLimit(.minutes(1))) func aKeyThatCannotBeSavedLeavesTheOldOneWorking() async throws {
            let old = try AuthKey(bytes: Array(repeating: 1, count: 16))
            let service = try service(ReadOnlyKeyStore(key: old), defaults())
            let strap = StrapModel(source: service, database: try service.sharedDatabase())
            await strap.setKey(try AuthKey(bytes: Array(repeating: 2, count: 16)))
            #expect(strap.problem == .keychain)
            #expect(strap.hasKey)
            await strap.sync()
            #expect(service.state == .running)
            await service.stop()
        }
    #endif
}
