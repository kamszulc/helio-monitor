import HelioStore

public enum AddressLookupError: Error, Equatable {
    /// No internet, or the service does not answer now. Worth asking again.
    case unavailable
    /// Nothing is there.
    case notFound
}

/// Turns an address into a point and back. The only thing that leaves the phone is what is asked here.
public protocol AddressLookup: Sendable {
    func point(at address: String) async throws(AddressLookupError) -> (address: String, coordinate: Coordinate)
    func address(at coordinate: Coordinate) async throws(AddressLookupError) -> String
}

extension HelioDatabase {
    /// Looks up everything that waits for it. Stops at the first question nobody can answer now; the rest waits for
    /// the next call.
    ///
    /// - Returns: True when a place got its point, so trainings may match it now.
    public func lookUpPlaces(with lookup: some AddressLookup) async throws -> Bool {
        var hasNewPoint = false
        for place in try await places() {
            do {
                switch place.lookup {
                case .done, .addressNotFound: continue
                case .waitingForPoint:
                    guard let address = place.address else { continue }
                    let found = try await lookup.point(at: address)
                    let isSaved = try await saveLookup(
                        address: found.address, coordinate: found.coordinate, isNotFound: false, of: place)
                    hasNewPoint = hasNewPoint || isSaved
                case .waitingForAddress:
                    guard let coordinate = place.coordinate else { continue }
                    let address = try await lookup.address(at: coordinate)
                    _ = try await saveLookup(address: address, coordinate: coordinate, isNotFound: false, of: place)
                }
            } catch AddressLookupError.unavailable {
                break
            } catch AddressLookupError.notFound {
                _ = try await saveLookup(
                    address: place.address, coordinate: place.coordinate, isNotFound: true, of: place)
            }
        }
        return hasNewPoint
    }
}
