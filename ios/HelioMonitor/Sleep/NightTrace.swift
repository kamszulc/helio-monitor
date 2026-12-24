import Foundation
import HelioAnalytics
import HelioProtocol
import HelioStore

/// One measure through one night, as the strap recorded it.
struct NightTrace: Equatable {
    /// A longer pause between measurements breaks the line.
    static let minuteGap = 5 * 60
    /// HRV, SpO₂ and breathing are measured every few minutes at best.
    static let sampleGap = 45 * 60

    let points: [TrendPoint]

    var lowest: Double? { points.compactMap(\.value).min() }
    var highest: Double? { points.compactMap(\.value).max() }

    init(_ samples: [Sample], longestGap: Int) {
        var points: [TrendPoint] = []
        var last: Int?
        for sample in samples.sorted(by: { $0.time < $1.time }) {
            if let last, sample.time - last > longestGap {
                points.append(TrendPoint(date: Date(timeIntervalSince1970: TimeInterval(last + 1)), value: nil))
            }
            points.append(TrendPoint(date: Date(timeIntervalSince1970: TimeInterval(sample.time)), value: sample.value))
            last = sample.time
        }
        self.points = points
    }

    static func load(_ measure: Measure, of night: Night, from database: HelioDatabase) async throws -> NightTrace {
        let time = night.sleepStart..<night.sleepEnd
        switch measure {
        case .hrv:
            let samples = try await database.records(.hrvRMSSD, in: time)
                .map { Sample(time: $0.time, value: $0.milliseconds) }
            return NightTrace(samples.filter { Night.Rules.rmssd.contains($0.value) }, longestGap: sampleGap)
        case .spo2:
            let samples = try await database.records(.sleepSpO2, in: time)
            return NightTrace(
                samples.map { Sample(time: $0.time, value: Double($0.percent)) }, longestGap: sampleGap)
        case .respiration:
            let samples = try await database.records(.breathRate, in: time)
            return NightTrace(
                samples.map { Sample(time: $0.time, value: Double($0.breathsPerMinute)) }, longestGap: sampleGap)
        case .skinTemperature:
            let samples = try await database.records(.skinTemperature, in: time).compactMap { minute in
                minute.skinCelsius.map { Sample(time: minute.time, value: $0) }
            }
            return NightTrace(samples, longestGap: minuteGap)
        default:
            let samples = try await database.records(.activity, in: time).compactMap { minute in
                minute.heartRate.map { Sample(time: minute.time, value: Double($0)) }
            }
            return NightTrace(samples, longestGap: minuteGap)
        }
    }
}
