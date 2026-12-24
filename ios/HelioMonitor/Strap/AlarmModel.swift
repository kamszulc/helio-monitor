import Foundation
import HelioLanguage
import HelioProtocol
import Observation

/// The alarms of the strap as last read from it. The strap is the only place where they are kept, so nothing here
/// changes before the strap has confirmed it.
@MainActor @Observable
final class AlarmModel {
    struct Known: Equatable, Codable, Sendable {
        var list: AlarmList
        var date: Date
    }

    /// Nil until the strap was asked for the first time.
    private(set) var known: Known?
    /// The change on its way to the strap.
    private(set) var saving: AlarmChange?
    private(set) var isReading = false
    private(set) var problem: AlarmProblem?

    private let source: any StrapSource
    private let store: AlarmStore?
    private let now: @Sendable () -> Date

    /// - Parameter store: Keeps the list between launches, to show it without the strap; nil to forget it.
    init(source: any StrapSource, store: AlarmStore?, known: Known?, now: @escaping @Sendable () -> Date) {
        self.source = source
        self.store = store
        self.now = now
        self.known = known ?? store?.load()
    }

    /// Reads the list and keeps up with it, until the connection ends or the caller is cancelled.
    func follow() async {
        guard source.isConnected else { return }
        // Listens first, so no change is missed.
        let changes = await source.alarmChanges()
        await refresh()
        guard let changes else { return }
        do {
            for try await _ in changes { await refresh() }
        } catch {
            // The connection ended; the next one reads the list again.
        }
    }

    func refresh() async {
        isReading = true
        defer { isReading = false }
        do {
            keep(try await source.alarms())
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = AlarmProblem(error, isSaving: false)
        }
    }

    /// True once the strap has the change. After a failure the list is read again, because it may have changed.
    func apply(_ change: AlarmChange) async -> Bool {
        guard saving == nil else { return false }
        saving = change
        defer { saving = nil }
        problem = nil
        do {
            keep(try await source.change(change))
            return true
        } catch {
            if let list = try? await source.alarms() { keep(list) }
            problem = AlarmProblem(error, isSaving: true)
            return false
        }
    }

    func dismissProblem() { problem = nil }

    /// For another strap, and when the user erases the data on the phone.
    func forget() {
        known = nil
        problem = nil
        store?.save(nil)
    }

    private func keep(_ list: AlarmList) {
        let new = Known(list: list, date: now())
        known = new
        store?.save(new)
    }
}

/// Alarm times are neither a secret nor a measurement of the body.
struct AlarmStore {
    var defaults = UserDefaults.standard
    private static let key = "strapAlarms"

    func load() -> AlarmModel.Known? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AlarmModel.Known.self, from: $0) }
    }

    func save(_ known: AlarmModel.Known?) {
        defaults.set(known.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }
}

/// Why the alarms could not be read or changed, and what the user can do about it.
enum AlarmProblem: Equatable, Sendable {
    case notRead
    /// The connection broke in the middle: nobody knows whether the strap has the change.
    case unsure
    case refused
    case full
    case changedOnStrap
    case unsupported

    init(_ error: any Error, isSaving: Bool) {
        switch error {
        case AlarmError.limitReached: self = .full
        case AlarmError.changedOnStrap: self = .changedOnStrap
        case AlarmError.notSaved, StrapError.rejected: self = .refused
        case AlarmError.unknownFormat, StrapError.endpointUnavailable, StrapError.malformedReply: self = .unsupported
        default: self = isSaving ? .unsure : .notRead
        }
    }

    var title: String {
        switch self {
        case .notRead: localized(.Strap.alarmProblemNotReadTitle)
        case .unsure: localized(.Strap.alarmProblemUnsureTitle)
        case .refused: localized(.Strap.alarmProblemRefusedTitle)
        case .full: localized(.Strap.alarmProblemFullTitle)
        case .changedOnStrap: localized(.Strap.alarmProblemChangedTitle)
        case .unsupported: localized(.Strap.alarmProblemUnsupportedTitle)
        }
    }

    var advice: String {
        switch self {
        case .notRead: localized(.Strap.alarmProblemNotReadAdvice)
        case .unsure: localized(.Strap.alarmProblemUnsureAdvice)
        case .refused: localized(.Strap.alarmProblemRefusedAdvice)
        case .full: localized(.Strap.alarmProblemFullAdvice)
        case .changedOnStrap: localized(.Strap.alarmProblemChangedAdvice)
        case .unsupported: localized(.Strap.alarmProblemUnsupportedAdvice)
        }
    }
}
