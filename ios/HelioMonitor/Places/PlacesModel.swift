import Foundation
import HelioProtocol
import HelioStore
import HelioSync
import Observation

/// The places of the user: finds their addresses, notices when the phone is at one, and names the trainings there.
///
/// Without any place the position is never read.
@MainActor @Observable final class PlacesModel {
    enum Position: Equatable {
        case found(Coordinate, accuracy: Double)
        case denied
        /// Only the approximate position is allowed.
        case imprecise
        case unknown
    }

    /// Follows the phone for as long as the app runs.
    static let shared = PlacesModel(
        location: SystemLocation(), lookup: AppleAddressLookup(), database: { StrapService.shared.database },
        defaults: .standard)
    /// Metres. A place needs a better point than a training does.
    static let worstAccuracy = 100.0
    private static let visitsKey = "placeVisits"
    private static let askedKey = "placeVisitsAsked"

    /// By name. Nil until they are read.
    private(set) var places: [WorkoutPlace]?
    /// The usual hours, by the start.
    private(set) var hours: [HourRule] = []
    /// Only trainings from before it get their kind from the hours.
    private(set) var hoursEnd: Date?
    /// Name of who the user trains with. Nil when there is none.
    private(set) var partner: String?
    private(set) var isLookingUp = false
    private(set) var hasFailed = false
    /// Changes when trainings may have got other kinds, or the partner another name.
    private(set) var labelVersion = 0
    /// The user wants the places of trainings of the strap too. Needs the permission `always` as well.
    private(set) var wantsVisits: Bool

    let location: any LocationSource
    private let lookup: any AddressLookup
    private let database: () -> HelioDatabase?
    private let defaults: UserDefaults?
    private let now: () -> Date
    private let internet: () -> AsyncStream<Void>
    @ObservationIgnored private var hasAskedAlways: Bool
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var hasNewQuestion = false

    /// - Parameter defaults: Nil to forget the settings with the object.
    init(
        location: any LocationSource, lookup: any AddressLookup, database: @escaping () -> HelioDatabase?,
        defaults: UserDefaults? = nil, now: @escaping () -> Date = { .now },
        internet: @escaping () -> AsyncStream<Void> = Internet.arrivals
    ) {
        self.location = location
        self.lookup = lookup
        self.database = database
        self.defaults = defaults
        self.now = now
        self.internet = internet
        wantsVisits = defaults?.bool(forKey: Self.visitsKey) ?? false
        hasAskedAlways = defaults?.bool(forKey: Self.askedKey) ?? false
        location.onVisit = { [weak self] stay in self?.receive(stay) }
    }

    isolated deinit { waiting?.cancel() }

    /// The shared one for the real data, one of its own for sample data.
    static func model(for data: AppData) -> PlacesModel {
        if data.demo != nil {
            return PlacesModel(
                location: DemoLocation(), lookup: DemoAddressLookup(), database: { data.database },
                now: { data.now })
        }
        if data.database === StrapService.shared.database { return shared }
        return PlacesModel(location: SystemLocation(), lookup: AppleAddressLookup(), database: { data.database })
    }

    /// Call at every launch, also in the background: iOS hands over a visit only then. And whenever something that
    /// failed may work now.
    func start() async {
        followVisits()
        await load()
        await lookUp()
    }

    func load() async {
        guard let database = database() else { return }
        do {
            let new = try await database.places()
            let hours = try await database.hourRules()
            let hoursEnd = Date(timeIntervalSince1970: TimeInterval(try await database.firstRun()))
            let partner = try await database.partnerName()
            if self.hours != hours { self.hours = hours }
            if self.hoursEnd != hoursEnd { self.hoursEnd = hoursEnd }
            if self.partner != partner { self.partner = partner }
            // Last: the screen shows everything once there are places.
            if places != new { places = new }
            hasFailed = false
            followVisits()
        } catch {
            hasFailed = true
        }
    }

    // MARK: - Changes

    /// False when it could not be stored. The address is looked up afterwards.
    func save(_ place: WorkoutPlace) async -> Bool {
        await change { try await $0.save(place) }
    }

    func delete(_ place: WorkoutPlace) async -> Bool {
        await change { try await $0.deletePlace(place.id) }
    }

    func save(_ rule: HourRule) async -> Bool {
        await change { try await $0.save(rule) }
    }

    func delete(_ rule: HourRule) async -> Bool {
        await change { try await $0.deleteHourRule(rule.id) }
    }

    /// - Parameter name: Empty to forget it.
    func setPartner(_ name: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != partner ?? "" else { return true }
        guard let database = database() else { return false }
        do {
            try await database.setPartnerName(name)
        } catch {
            return false
        }
        await load()
        labelVersion += 1
        return true
    }

    private func change(_ work: (HelioDatabase) async throws -> Void) async -> Bool {
        guard let database = database() else { return false }
        do {
            try await work(database)
        } catch {
            return false
        }
        await load()
        await updateLabels()
        Task { await lookUp() }
        return true
    }

    private func updateLabels() async {
        try? await database()?.updateKinds(now: now())
        labelVersion += 1
    }

    // MARK: - Addresses

    private var isWaiting: Bool {
        places?.contains { [.waitingForPoint, .waitingForAddress].contains($0.lookup) } ?? false
    }

    /// Asks about everything that waits, and again when the internet comes back.
    private func lookUp() async {
        guard let database = database(), isWaiting else { return }
        hasNewQuestion = true
        guard !isLookingUp else { return }
        isLookingUp = true
        while hasNewQuestion {
            hasNewQuestion = false
            let hasNewPoint = (try? await database.lookUpPlaces(with: lookup)) ?? false
            await load()
            if hasNewPoint { await updateLabels() }
        }
        isLookingUp = false
        guard isWaiting, waiting == nil else { return }
        waiting = Task { [weak self, internet] in
            for await _ in internet() {
                await self?.lookUp()
                guard let self, isWaiting else { break }
            }
            self?.waiting = nil
        }
    }

    // MARK: - Position

    /// For a new place. Asks for the permission the first time.
    func here() async -> Position {
        if location.access == .notAsked {
            location.askWhenInUse()
            for await access in Observations({ [location] in location.access }) where access != .notAsked { break }
        }
        guard location.access.isAllowed else { return .denied }
        guard location.isPrecise else { return .imprecise }
        guard let reading = await location.read(), (0...Self.worstAccuracy).contains(reading.accuracy) else {
            return .unknown
        }
        return .found(reading.coordinate, accuracy: reading.accuracy)
    }

    /// What the user trains where the phone is now, for a workout that has just started. Never asks for anything.
    func kindHere() async -> WorkoutKind? {
        guard location.access.isAllowed, let database = database(), let places = try? await database.places(),
            !places.isEmpty, let reading = await location.read()
        else { return nil }
        try? await database.save(reading)
        return PlaceMatcher(places).place(at: reading.coordinate, accuracy: reading.accuracy)?.kind
    }

    // MARK: - Visits

    var isWatchingVisits: Bool { wantsVisits && location.access == .always }

    /// - Returns: False when only Settings can help, because iOS does not ask again.
    func setVisits(_ isOn: Bool) -> Bool {
        wantsVisits = isOn
        defaults?.set(isOn, forKey: Self.visitsKey)
        followVisits()
        guard isOn, location.access != .always else { return true }
        guard !hasAskedAlways else { return false }
        hasAskedAlways = true
        defaults?.set(true, forKey: Self.askedKey)
        location.askAlways()
        return true
    }

    /// Until the places are read there may be some.
    private func followVisits() { location.watchVisits(isWatchingVisits && places?.isEmpty != true) }

    private func receive(_ stay: Stay) {
        guard wantsVisits, let database = database() else { return }
        let background = BackgroundTime("visit")
        Task {
            defer { background.end() }
            guard let places = try? await database.places(), !places.isEmpty else { return }
            try? await database.save(stay)
            await updateLabels()
        }
    }
}
