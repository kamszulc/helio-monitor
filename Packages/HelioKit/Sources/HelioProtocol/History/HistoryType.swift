/// One-byte code of a kind of history data (unstrap docs/protocol/02 §2). Any code is a valid value; the names
/// are the ones the app reads.
public struct HistoryType: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let activity = HistoryType(rawValue: 1)
    public static let workoutSummary = HistoryType(rawValue: 5)
    /// One workout's samples; fetched right after its summary, from the same cursor.
    public static let workoutDetail = HistoryType(rawValue: 6)
    public static let pai = HistoryType(rawValue: 13)
    public static let stressSingle = HistoryType(rawValue: 18)
    public static let stressAllDay = HistoryType(rawValue: 19)
    public static let spo2Single = HistoryType(rawValue: 37)
    public static let spo2Sleep = HistoryType(rawValue: 38)
    public static let skinTemperature = HistoryType(rawValue: 46)
    public static let sleepBreathRate = HistoryType(rawValue: 56)
    public static let restingHeartRate = HistoryType(rawValue: 58)
    public static let workoutEffect = HistoryType(rawValue: 59)
    public static let dailyMaxHeartRate = HistoryType(rawValue: 61)
    public static let recoveryHeartRate = HistoryType(rawValue: 70)
    public static let sleep = HistoryType(rawValue: 72)
    public static let hrvRMSSD = HistoryType(rawValue: 73)
    public static let secondHeartRate = HistoryType(rawValue: 76)
    public static let hrvSDNN = HistoryType(rawValue: 78)
    public static let restingHeartRateRealtime = HistoryType(rawValue: 86)
    public static let secondHeartRateV2 = HistoryType(rawValue: 87)
    public static let activityExtended = HistoryType(rawValue: 88)

    /// The START size of activity is a number of records; for all other types it is a number of bytes, after
    /// decompression. Verified on firmware 3.25.0.3.
    var sizeCountsRecords: Bool { self == .activity }
}
