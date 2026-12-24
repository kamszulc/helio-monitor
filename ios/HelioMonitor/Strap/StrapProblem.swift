import HelioBLE
import HelioLanguage
import HelioProtocol
import HelioSync

/// Why the strap could not be read, and what the user can do about it.
enum StrapProblem: Equatable, Sendable {
    /// `bluetoothOff`, `noPermission`, `unsupported`, `notFound` or `busy`.
    case link(BluetoothStatus)
    case connectionLost
    case wrongKey
    case rejected
    /// The Keychain did not give the key or did not take it.
    case keychain
    case fastCharging
    /// Connected, but the sync ended without any history.
    case noHistory
    /// Some of the data could not be read.
    case incomplete([HistoryType])
    case storage

    init(_ error: any Error) {
        switch error {
        case let error as BluetoothError:
            switch error {
            case .bluetoothOff: self = .link(.bluetoothOff)
            case .noPermission: self = .link(.noPermission)
            case .unsupported: self = .link(.unsupported)
            case .notFound, .unexpectedDevice: self = .link(.notFound)
            case .busy: self = .link(.busy)
            case .missingCharacteristic, .operationFailed, .operationTimedOut: self = .connectionLost
            }
        case StrapError.wrongKey: self = .wrongKey
        case StrapError.authenticationFailed: self = .rejected
        case StrapError.timeout(.connecting): self = .link(.notFound)
        case is StrapError, is HistoryError: self = .connectionLost
        case is KeychainKeyStore.Failure: self = .keychain
        default: self = .storage
        }
    }

    /// Nil when everything was read.
    init?(_ report: SyncReport) {
        let failures = report.failures
        if failures.isEmpty { return nil }
        if failures.values.contains(.history(.refused(.fastRecharge))) {
            self = .fastCharging
        } else if failures.values.contains(.other) {
            self = .storage
        } else {
            self = .incomplete(failures.keys.sorted { $0.rawValue < $1.rawValue })
        }
    }

    var title: String {
        switch self {
        case .link(let status): status.title
        case .connectionLost: localized(.Strap.problemConnectionLostTitle)
        case .wrongKey: localized(.Strap.problemWrongKeyTitle)
        case .rejected: localized(.Strap.problemRejectedTitle)
        case .keychain: localized(.Strap.problemKeychainTitle)
        case .fastCharging: localized(.Strap.problemFastChargingTitle)
        case .noHistory: localized(.Strap.problemNoHistoryTitle)
        case .incomplete: localized(.Strap.problemIncompleteTitle)
        case .storage: localized(.Strap.problemStorageTitle)
        }
    }

    var advice: String {
        switch self {
        case .link(let status): status.advice ?? localized(.Strap.problemRetryAdvice)
        case .connectionLost: localized(.Strap.problemConnectionLostAdvice)
        case .wrongKey:
            localized(.Strap.problemWrongKeyAdvice)
        case .rejected:
            localized(.Strap.problemRejectedAdvice)
        case .keychain: localized(.Strap.problemKeychainAdvice)
        case .fastCharging: localized(.Strap.problemFastChargingAdvice)
        case .noHistory: localized(.Strap.problemNoHistoryAdvice)
        case .incomplete(let types):
            localized(.Strap.problemIncompleteAdvice(types: HistoryType.titles(types)))
        case .storage: localized(.Strap.problemStorageAdvice)
        }
    }

    var symbol: String {
        switch self {
        case .wrongKey, .keychain, .rejected: "key"
        case .link(.noPermission): "hand.raised"
        case .fastCharging: "bolt"
        case .incomplete, .storage, .noHistory: "exclamationmark.triangle"
        case .link, .connectionLost: "antenna.radiowaves.left.and.right.slash"
        }
    }

    enum Remedy { case openSettings, enterKey }

    /// Something other than trying again.
    var remedy: Remedy? {
        switch self {
        case .link(.noPermission): .openSettings
        case .wrongKey, .rejected: .enterKey
        default: nil
        }
    }
}

extension HistoryType {
    /// What the user gets from this type.
    var title: String {
        switch self {
        case .activity, .activityExtended: localized(.Strap.historyActivity)
        case .sleep: localized(.Strap.historySleep)
        case .hrvRMSSD, .hrvSDNN: "HRV"
        case .restingHeartRate, .restingHeartRateRealtime: localized(.Strap.historyRestingHeartRate)
        case .spo2Single, .spo2Sleep: "SpO₂"
        case .stressAllDay, .stressSingle: localized(.Strap.historyStress)
        case .sleepBreathRate: localized(.Strap.historyBreathing)
        case .skinTemperature: localized(.Strap.historySkinTemperature)
        case .secondHeartRate, .secondHeartRateV2: localized(.Strap.historySecondHeartRate)
        case .dailyMaxHeartRate: localized(.Strap.historyDailyMaxHeartRate)
        case .workoutSummary, .workoutDetail, .workoutEffect, .recoveryHeartRate: localized(.Strap.historyWorkouts)
        case .pai: "PAI"
        default: localized(.Strap.historyOther)
        }
    }

    static func titles(_ types: [HistoryType]) -> String {
        var titles: [String] = []
        for type in types where !titles.contains(type.title) { titles.append(type.title) }
        return titles.joined(separator: ", ")
    }
}
