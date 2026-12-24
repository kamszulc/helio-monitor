/// What went wrong while talking to the strap. Descriptions are English, for logs; screens have their own texts.
public enum StrapError: Error, Equatable, Sendable {
    public enum Operation: Equatable, Sendable {
        case connecting
        case versionQuery
        case acknowledgement
        case request(endpoint: UInt16)
    }

    /// The session is not connected yet, or was closed with `disconnect()`.
    case notConnected
    /// The link broke: out of range, strap switched off, taken over by another phone.
    case connectionLost
    /// A `StrapSession` serves one connection; create a new one to connect again.
    case sessionAlreadyUsed
    case timeout(Operation)
    /// The strap does not accept the auth key: it has another one (`0x26`) or none (`0x07`, it was unbound).
    /// Trying again with the same key makes no sense.
    case wrongKey(AuthStatus)
    case authenticationFailed(AuthStatus)
    /// The command is not on the closed list in docs/en/ARCHITECTURE.md. Nothing was sent.
    case commandNotAllowed
    /// The strap's service list does not contain the endpoint.
    case endpointUnavailable(UInt16)
    case malformedReply(endpoint: UInt16)
    /// The strap understood the command and refused it.
    case rejected(endpoint: UInt16, status: UInt8)
}

extension StrapError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .notConnected: "Not connected to the strap"
        case .connectionLost: "The connection to the strap was lost"
        case .sessionAlreadyUsed: "The session was already used for a connection"
        case .timeout(.connecting): "Could not connect to the strap in time"
        case .timeout(.versionQuery): "No reply to the channel version query"
        case .timeout(.acknowledgement): "No acknowledgement from the strap"
        case .timeout(.request(let endpoint)): "No reply on endpoint \(endpoint.hexString)"
        case .wrongKey(let status): "The strap does not accept the auth key: \(status)"
        case .authenticationFailed(let status): "Authentication failed: \(status)"
        case .commandNotAllowed: "The command is not on the list of allowed commands"
        case .endpointUnavailable(let endpoint): "The strap does not offer endpoint \(endpoint.hexString)"
        case .malformedReply(let endpoint): "Malformed reply on endpoint \(endpoint.hexString)"
        case .rejected(let endpoint, let status): "Endpoint \(endpoint.hexString) refused the command, status \(status)"
        }
    }
}

extension UInt16 {
    var hexString: String { "0x" + [UInt8(self >> 8), UInt8(self & 0xFF)].hex }
}
