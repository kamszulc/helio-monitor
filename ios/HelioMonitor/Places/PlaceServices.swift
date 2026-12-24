import CoreLocation
import HelioStore
import HelioSync
import MapKit
import Network

enum LocationAccess {
    case notAsked, denied, whenInUse, always

    var isAllowed: Bool { self == .whenInUse || self == .always }
}

/// The part of Core Location the places need. No tracking: one reading when asked, and visits, which iOS notices by
/// itself. Conforming types are `@Observable`.
@MainActor protocol LocationSource: AnyObject {
    var access: LocationAccess { get }
    /// False when the user gives only the approximate position, which is good for nothing here.
    var isPrecise: Bool { get }
    var onVisit: (Stay) -> Void { get set }

    func askWhenInUse()
    /// iOS asks only once, and says nothing when the user keeps "while using".
    func askAlways()
    /// Where the phone is now. Nil when nobody knows; never asks for permission.
    func read() async -> Stay?
    func watchVisits(_ isOn: Bool)
}

@MainActor @Observable final class SystemLocation: NSObject, LocationSource {
    private(set) var access = LocationAccess.notAsked
    private(set) var isPrecise = true
    @ObservationIgnored var onVisit: (Stay) -> Void = { _ in }
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var readers: [CheckedContinuation<Stay?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        updateAccess()
    }

    func askWhenInUse() { manager.requestWhenInUseAuthorization() }
    func askAlways() { manager.requestAlwaysAuthorization() }

    func read() async -> Stay? {
        guard access.isAllowed else { return nil }
        return await withCheckedContinuation { reader in
            readers.append(reader)
            if readers.count == 1 { manager.requestLocation() }
        }
    }

    func watchVisits(_ isOn: Bool) {
        if isOn { manager.startMonitoringVisits() } else { manager.stopMonitoringVisits() }
    }

    private func updateAccess() {
        access =
            switch manager.authorizationStatus {
            case .notDetermined: .notAsked
            case .authorizedAlways: .always
            case .authorizedWhenInUse: .whenInUse
            default: .denied
            }
        isPrecise = manager.accuracyAuthorization == .fullAccuracy
    }

    private func answer(_ stay: Stay?) {
        let waiting = readers
        readers = []
        for reader in waiting { reader.resume(returning: stay) }
    }
}

/// Core Location calls on the thread that made the manager, which is the main one.
extension SystemLocation: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { updateAccess() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // An old position could be from the way here.
        let stay = locations.last.flatMap { location in
            abs(location.timestamp.timeIntervalSinceNow) < 60 ? Stay(location) : nil
        }
        MainActor.assumeIsolated { answer(stay) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        MainActor.assumeIsolated { answer(nil) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        guard let stay = Stay(visit) else { return }
        MainActor.assumeIsolated { onVisit(stay) }
    }
}

extension Stay {
    /// One reading.
    init(_ location: CLLocation) {
        let time = Int(location.timestamp.timeIntervalSince1970)
        self.init(
            coordinate: Coordinate(location.coordinate), accuracy: location.horizontalAccuracy, arrival: time,
            departure: time)
    }

    /// Nil when iOS does not know since when: the visit began before anyone watched.
    init?(_ visit: CLVisit) {
        self.init(
            coordinate: Coordinate(visit.coordinate), accuracy: visit.horizontalAccuracy, from: visit.arrivalDate,
            to: visit.departureDate)
    }

    /// iOS writes `distantPast` and `distantFuture` for a time it does not know.
    init?(coordinate: Coordinate, accuracy: Double, from arrival: Date, to departure: Date) {
        guard arrival != .distantPast else { return nil }
        self.init(
            coordinate: coordinate, accuracy: accuracy, arrival: Int(arrival.timeIntervalSince1970),
            departure: departure == .distantFuture ? nil : Int(departure.timeIntervalSince1970))
    }
}

extension Coordinate {
    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

/// Asks Apple. Sends the address or the point, nothing else.
struct AppleAddressLookup: AddressLookup {
    /// Where to look first when the same address is in many countries: the country of the phone's region setting.
    /// Nil for one that is not on the list, and then Apple decides.
    static func searchRegion(of region: Locale.Region?) -> MKCoordinateRegion? {
        guard let area = region.flatMap({ countries[$0.identifier] }) else { return nil }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: area.0, longitude: area.1),
            span: MKCoordinateSpan(latitudeDelta: area.2, longitudeDelta: area.3))
    }

    /// Roughly: latitude and longitude of the middle, then how many degrees the country covers.
    private static let countries: [String: (Double, Double, Double, Double)] = [
        "PL": (52, 19, 6, 11),
        "US": (39, -98, 25, 58),
        "GB": (54, -2.5, 10, 9),
        "IE": (53.4, -8, 4, 5),
        "DE": (51, 10.4, 8, 9),
        "FR": (46.6, 2.4, 10, 13),
        "ES": (40, -3.5, 8, 13),
        "PT": (39.6, -8, 5, 3),
        "IT": (42.5, 12.5, 11, 12),
        "NL": (52.2, 5.3, 3, 4),
        "BE": (50.6, 4.6, 2, 4),
        "CH": (46.8, 8.2, 2, 5),
        "AT": (47.6, 14, 3, 8),
        "CZ": (49.8, 15.5, 2.5, 7),
        "SK": (48.7, 19.5, 2, 6),
        "UA": (49, 31, 8, 18),
        "LT": (55.2, 23.9, 3, 6),
        "LV": (56.9, 24.6, 3, 7),
        "EE": (58.7, 25.5, 3, 7),
        "DK": (56, 10.5, 4, 7),
        "SE": (62, 16, 14, 13),
        "NO": (64, 13, 14, 22),
        "FI": (64.5, 26, 11, 12),
        "IS": (65, -19, 3, 11),
        "GR": (39, 23, 7, 9),
        "HU": (47.2, 19.4, 3, 7),
        "RO": (45.9, 25, 5, 10),
        "BG": (42.7, 25.3, 3, 7),
        "HR": (44.5, 16.5, 4, 6),
        "SI": (46.1, 14.8, 2, 3),
        "RS": (44, 21, 4, 4),
        "TR": (39, 35, 7, 19),
        "CA": (56, -96, 40, 85),
        "MX": (23.6, -102, 19, 31),
        "BR": (-10, -52, 39, 39),
        "AR": (-38, -65, 33, 21),
        "CL": (-35, -71, 39, 9),
        "CO": (4, -73, 17, 13),
        "AU": (-26, 134, 34, 41),
        "NZ": (-41.5, 173, 13, 13),
        "JP": (37, 138, 21, 23),
        "KR": (36, 128, 5, 5),
        "CN": (35, 104, 36, 62),
        "IN": (22, 79, 29, 29),
        "ID": (-2, 118, 17, 46),
        "PH": (12.5, 122, 16, 10),
        "SG": (1.35, 103.8, 0.5, 0.6),
        "TH": (15, 101, 15, 8),
        "VN": (16, 106, 15, 8),
        "MY": (4, 109, 7, 20),
        "AE": (24, 54, 4, 6),
        "IL": (31.4, 35, 4, 2),
        "SA": (24, 45, 16, 22),
        "EG": (27, 30, 10, 12),
        "ZA": (-29, 25, 13, 17),
    ]

    @MainActor func point(
        at address: String
    ) async throws(AddressLookupError) -> (address: String, coordinate: Coordinate) {
        guard let request = MKGeocodingRequest(addressString: address) else { throw .notFound }
        request.preferredLocale = Wording.locale
        if let region = Self.searchRegion(of: Locale.current.region) { request.region = region }
        do {
            guard let item = try await request.mapItems.first else { throw AddressLookupError.notFound }
            return (item.address.map(Self.text) ?? address, Coordinate(item.location.coordinate))
        } catch {
            throw Self.reason(error)
        }
    }

    @MainActor func address(at coordinate: Coordinate) async throws(AddressLookupError) -> String {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else { throw .notFound }
        request.preferredLocale = Wording.locale
        do {
            guard let address = try await request.mapItems.first?.address else { throw AddressLookupError.notFound }
            return Self.text(address)
        } catch {
            throw Self.reason(error)
        }
    }

    private static func text(_ address: MKAddress) -> String {
        (address.shortAddress ?? address.fullAddress).split(whereSeparator: \.isNewline).joined(separator: ", ")
    }

    /// Anything but a clear "not there" is worth another try.
    static func reason(_ error: any Error) -> AddressLookupError {
        if let error = error as? AddressLookupError { return error }
        let isMissing =
            (error as? MKError)?.code == .placemarkNotFound || (error as? CLError)?.code == .geocodeFoundNoResult
        return isMissing ? .notFound : .unavailable
    }
}

/// Speaks up when the internet is there: at once, and whenever it comes back.
enum Internet {
    static func arrivals() -> AsyncStream<Void> {
        AsyncStream { output in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in if path.status == .satisfied { output.yield() } }
            output.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .main)
        }
    }
}

/// Sample data never asks for a permission and never uses the network.
@MainActor @Observable final class DemoLocation: LocationSource {
    private(set) var access = LocationAccess.whenInUse
    let isPrecise = true
    @ObservationIgnored var onVisit: (Stay) -> Void = { _ in }

    func askWhenInUse() {}
    func askAlways() { access = .always }
    func read() async -> Stay? {
        try? await Task.sleep(for: .seconds(1))
        return Stay(coordinate: Coordinate(latitude: 10.2, longitude: -40), accuracy: 12, arrival: 0, departure: 0)
    }
    func watchVisits(_ isOn: Bool) {}
}

struct DemoAddressLookup: AddressLookup {
    func point(at address: String) async throws(AddressLookupError) -> (address: String, coordinate: Coordinate) {
        throw .unavailable
    }
    func address(at coordinate: Coordinate) async throws(AddressLookupError) -> String { throw .unavailable }
}
