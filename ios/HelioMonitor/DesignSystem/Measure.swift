import HelioLanguage
import SwiftUI

/// Name, symbol and colour of every measure. One colour per measure on every screen.
enum Measure: String, CaseIterable, Identifiable, Hashable {
    case recovery, sleep, hrv, restingHeartRate, liveHeartRate
    case stress, spo2, skinTemperature, respiration, steps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recovery: localized(.Common.measureRecovery)
        case .sleep: localized(.Common.measureSleep)
        case .hrv: localized(.Common.measureHrv)
        case .restingHeartRate: localized(.Common.measureRestingHeartRate)
        case .liveHeartRate: localized(.Common.measureLiveHeartRate)
        case .stress: localized(.Common.measureStress)
        case .spo2: localized(.Common.measureSpo2)
        case .skinTemperature: localized(.Common.measureSkinTemperature)
        case .respiration: localized(.Common.measureRespiration)
        case .steps: localized(.Common.measureSteps)
        }
    }

    /// For small tiles; VoiceOver always reads the full title.
    var shortTitle: String {
        self == .skinTemperature ? localized(.Common.measureSkinTemperatureShort) : title
    }

    var symbol: String {
        switch self {
        case .recovery: "bolt.fill"
        case .sleep: "bed.double.fill"
        case .hrv: "waveform.path.ecg"
        case .restingHeartRate: "heart"
        case .liveHeartRate: "heart.fill"
        case .stress: "brain.head.profile"
        case .spo2: "drop.fill"
        case .skinTemperature: "thermometer.medium"
        case .respiration: "lungs.fill"
        case .steps: "figure.walk"
        }
    }

    var tint: ColorToken {
        switch self {
        case .recovery: DS.Palette.recovery
        case .sleep: DS.Palette.sleep
        case .hrv: DS.Palette.hrv
        case .restingHeartRate, .liveHeartRate: DS.Palette.heartRate
        case .stress: DS.Palette.stress
        case .spo2: DS.Palette.spo2
        case .skinTemperature: DS.Palette.skinTemperature
        case .respiration: DS.Palette.respiration
        case .steps: DS.Palette.steps
        }
    }
}
