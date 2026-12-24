/// Why a piece of history could not be fetched. A lost link is a `StrapError`.
public enum HistoryError: Error, Equatable, Sendable {
    /// No reply to the request for data.
    case noReply
    /// The strap answered the request with an error.
    case refused(HistoryStatus)
    case malformedReply
    /// The strap stopped sending before the end.
    case dataStopped
    /// The strap ended the transfer with an error.
    case transferFailed(HistoryStatus)
    case packetGap(expected: UInt8, received: UInt8)
    /// The CRC-32 is wrong or missing.
    case checksumMismatch
    case decompressionFailed
    /// `expected` counts records for activity and bytes for other types; `received` is always bytes.
    case sizeMismatch(expected: Int, received: Int)
    case tooLarge
    /// The cursor moved, but the strap offers data from the same time as before.
    case repeatedTime
    /// `HistoryClient` does one exchange at a time.
    case alreadyFetching

    var isWorthRetrying: Bool {
        switch self {
        case .refused(let status), .transferFailed(let status): status.isTemporary
        case .noReply, .malformedReply, .dataStopped, .packetGap, .checksumMismatch, .decompressionFailed,
            .sizeMismatch:
            true
        case .tooLarge, .repeatedTime, .alreadyFetching: false
        }
    }
}
