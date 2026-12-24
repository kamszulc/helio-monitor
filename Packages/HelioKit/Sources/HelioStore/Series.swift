import Foundation
import GRDB
import HelioProtocol

/// One kind of timed measurement and the table that holds it, for example `.activity` or `.hrvRMSSD`.
public struct Series<Record: Sendable>: Sendable {
    typealias Values = [(any DatabaseValueConvertible)?]

    let table: String
    /// Without `time` and `utc_offset`, which every table has first.
    let columns: [String]
    let key: String
    /// Has `is_imported`: a record of the strap takes the place of an imported one.
    let isImportable: Bool
    let time: @Sendable (Record) -> Int
    /// As the strap recorded it; nil when it did not.
    let utcOffset: @Sendable (Record) -> Int?
    let values: @Sendable (Record) -> Values
    /// `time`, `utc_offset`, then `columns`.
    let record: @Sendable (Row) throws -> Record

    init(
        _ table: String, _ columns: [String], key: String = "time", isImportable: Bool = false,
        time: @escaping @Sendable (Record) -> Int,
        utcOffset: @escaping @Sendable (Record) -> Int? = { _ in nil },
        values: @escaping @Sendable (Record) -> Values,
        record: @escaping @Sendable (Row) throws -> Record
    ) {
        self.table = table
        self.columns = columns
        self.key = key
        self.isImportable = isImportable
        self.time = time
        self.utcOffset = utcOffset
        self.values = values
        self.record = record
    }

    var selection: String { "SELECT \((["time", "utc_offset"] + columns).joined(separator: ", ")) FROM \(table)" }

    /// Leaves a row that would not change alone, so it does not count as a change.
    private var upsert: String {
        let updated = ["utc_offset"] + columns + (isImportable ? ["is_imported"] : [])
        let all = ["time"] + updated
        return """
            INSERT INTO \(table) (\(all.joined(separator: ", ")))
            VALUES (\(all.map { $0 == "is_imported" ? "0" : "?" }.joined(separator: ", ")))
            \(SQL.replaceWhenDifferent(key: key, updated))
            """
    }

    /// The newest version of a record replaces the stored one. Returns the first local day that changed.
    func save(_ records: [Record], timeZone: TimeZone, in db: Database) throws -> CalendarDay? {
        let statement = try db.cachedStatement(sql: upsert)
        var firstChanged: Int?
        for record in records {
            let time = time(record)
            let offset = utcOffset(record) ?? timeZone.utcOffset(at: time)
            let changes = db.totalChangesCount
            try statement.execute(arguments: StatementArguments([time, offset] + values(record)))
            if db.totalChangesCount != changes {
                firstChanged = min(firstChanged ?? .max, (time + offset) / 86_400)
            }
        }
        return firstChanged.map(CalendarDay.init(number:))
    }
}

enum SQL {
    static func replaceWhenDifferent(key: String, _ columns: [String]) -> String {
        """
        ON CONFLICT (\(key)) DO UPDATE SET \(columns.map { "\($0) = excluded.\($0)" }.joined(separator: ", "))
        WHERE (\(columns.joined(separator: ", "))) IS NOT (\(columns.map { "excluded.\($0)" }.joined(separator: ", ")))
        """
    }
}

extension TimeZone {
    func utcOffset(at time: Int) -> Int {
        secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(time)))
    }
}

extension CalendarDay {
    /// Days since 1970-01-01.
    package init(number: Int) {
        self.init(epochSeconds: number * 86_400, timeZone: .gmt)
    }

    package var number: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let midnight = calendar.date(from: DateComponents(year: year, month: month, day: day))
        return Int((midnight?.timeIntervalSince1970 ?? 0) / 86_400)
    }

    /// Reads `description`.
    init?(_ text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }
}

/// Lists that are only ever read whole are stored as JSON.
enum JSON {
    static func encode(_ value: some Encodable) -> String {
        // Arrays of optional numbers cannot fail: the parsers let no NaN or infinity through.
        guard let data = try? JSONEncoder().encode(value) else { preconditionFailure("not encodable as JSON") }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode<Value: Decodable>(_ text: String) throws -> Value {
        try JSONDecoder().decode(Value.self, from: Data(text.utf8))
    }
}

// MARK: - The series

extension Series where Record == ActivityMinute {
    /// Type 1: movement, steps and heart rate of every minute.
    public static var activity: Self {
        Series(
            "activity_minute", ["raw_mode", "intensity", "steps", "heart_rate", "raw_sleep"], isImportable: true,
            time: \.time,
            values: { [Int($0.rawMode), $0.intensity, $0.steps, $0.heartRate, Data($0.rawSleep)] },
            record: {
                ActivityMinute(
                    time: $0[0], rawMode: $0[2], intensity: $0[3], steps: $0[4], heartRate: $0[5],
                    rawSleep: [UInt8]($0[6] as Data))
            })
    }
}

extension Series where Record == ActivityDetailMinute {
    /// Type 88.
    public static var activityExtended: Self {
        Series(
            "activity_detail_minute",
            [
                "version", "raw_distance_type", "floors", "run_duration", "fat_burn_duration", "stand_duration",
                "walk_duration", "sit_duration", "steps", "calories", "distance_cm",
            ],
            time: \.time,
            values: {
                [
                    $0.version, $0.rawDistanceType, $0.floors, $0.runDuration, $0.fatBurnDuration, $0.standDuration,
                    $0.walkDuration, $0.sitDuration, $0.steps, $0.calories, $0.distanceCentimetres,
                ]
            },
            record: {
                ActivityDetailMinute(
                    time: $0[0], version: $0[2], rawDistanceType: $0[3], floors: $0[4], runDuration: $0[5],
                    fatBurnDuration: $0[6], standDuration: $0[7], walkDuration: $0[8], sitDuration: $0[9],
                    steps: $0[10], calories: $0[11], distanceCentimetres: $0[12])
            })
    }
}

extension Series where Record == SecondHeartRate {
    /// Types 76 and 87.
    public static var heartRate: Self {
        Series(
            "heart_rate", ["heart_rate"], time: \.time, values: { [$0.heartRate] },
            record: { SecondHeartRate(time: $0[0], heartRate: $0[2]) })
    }
}

extension Series where Record == HRVSample {
    /// Type 73.
    public static var hrvRMSSD: Self { hrv("hrv_rmssd") }
    /// Type 78.
    public static var hrvSDNN: Self { hrv("hrv_sdnn") }

    private static func hrv(_ table: String) -> Self {
        Series(
            table, ["milliseconds"], time: \.time, utcOffset: \.utcOffset, values: { [$0.milliseconds] },
            record: { HRVSample(time: $0[0], utcOffset: $0[1], milliseconds: $0[2]) })
    }
}

extension Series where Record == DailyHeartRate {
    /// Type 58.
    public static var restingHeartRate: Self { daily("resting_heart_rate") }
    /// Type 61.
    public static var dailyMaxHeartRate: Self { daily("daily_max_heart_rate") }

    private static func daily(_ table: String) -> Self {
        Series(
            table, ["heart_rate"], time: \.time, utcOffset: \.utcOffset, values: { [$0.heartRate] },
            record: { DailyHeartRate(time: $0[0], utcOffset: $0[1], heartRate: $0[2]) })
    }
}

extension Series where Record == RealtimeRestingHeartRate {
    /// Type 86.
    public static var restingHeartRateRealtime: Self {
        Series(
            "resting_heart_rate_realtime", ["heart_rate", "baseline", "raw_level"], time: \.time,
            utcOffset: \.utcOffset, values: { [$0.heartRate, $0.baseline, $0.rawLevel] },
            record: {
                RealtimeRestingHeartRate(
                    time: $0[0], utcOffset: $0[1], heartRate: $0[2], baseline: $0[3], rawLevel: $0[4])
            })
    }
}

extension Series where Record == SpO2Reading {
    /// Type 37.
    public static var spo2: Self {
        Series(
            "spo2", ["percent", "is_automatic", "preceding_samples"], time: \.time,
            values: { [$0.percent, $0.isAutomatic, JSON.encode($0.precedingSamples)] },
            record: {
                SpO2Reading(
                    time: $0[0], percent: $0[2], isAutomatic: $0[3], precedingSamples: try JSON.decode($0[4]))
            })
    }
}

extension Series where Record == SleepSpO2Sample {
    /// Type 38.
    public static var sleepSpO2: Self {
        Series(
            "sleep_spo2", ["percent", "raw_duration", "raw_details"], time: \.time,
            values: { [$0.percent, $0.rawDuration, Data($0.rawDetails)] },
            record: {
                SleepSpO2Sample(
                    time: $0[0], percent: $0[2], rawDuration: $0[3], rawDetails: [UInt8]($0[4] as Data))
            })
    }
}

extension Series where Record == StressSample {
    /// Types 18 and 19. The same second can have one of each.
    public static var stress: Self {
        Series(
            "stress", ["is_all_day", "stress"], key: "time, is_all_day", time: \.time,
            values: { [$0.isAllDay, $0.stress] },
            record: { StressSample(time: $0[0], stress: $0[3], isAllDay: $0[2]) })
    }
}

extension Series where Record == SkinTemperatureMinute {
    /// Type 46.
    public static var skinTemperature: Self {
        Series(
            "skin_temperature", ["skin_celsius", "ambient_celsius"], time: \.time,
            values: { [$0.skinCelsius, $0.ambientCelsius] },
            record: { SkinTemperatureMinute(time: $0[0], skinCelsius: $0[2], ambientCelsius: $0[3]) })
    }
}

extension Series where Record == BreathRateSample {
    /// Type 56.
    public static var breathRate: Self {
        Series(
            "breath_rate", ["breaths_per_minute", "raw_signal_to_noise", "raw_channel"], time: \.time,
            utcOffset: \.utcOffset, values: { [$0.breathsPerMinute, $0.rawSignalToNoise, $0.rawChannel] },
            record: {
                BreathRateSample(
                    time: $0[0], utcOffset: $0[1], breathsPerMinute: $0[2], rawSignalToNoise: $0[3],
                    rawChannel: $0[4])
            })
    }
}

extension Series where Record == PAIRecord {
    /// Type 13.
    public static var pai: Self {
        Series(
            "pai",
            [
                "version", "activity_scores", "next_activity_scores", "low_pai", "low_minutes", "low_limit",
                "medium_pai", "medium_minutes", "medium_limit", "high_pai", "high_minutes", "high_limit", "daily",
                "total", "resting_heart_rate", "max_heart_rate", "raw_index", "raw_type", "raw_gender", "age",
            ],
            time: \.time, utcOffset: \.utcOffset,
            values: {
                [$0.version, JSON.encode($0.activityScores), JSON.encode($0.nextActivityScores)]
                    + [$0.low, $0.medium, $0.high].flatMap { zone -> Values in [zone.pai, zone.minutes, zone.limit] }
                    + [$0.daily, $0.total, $0.restingHeartRate, $0.maxHeartRate]
                    + [$0.rawIndex, $0.rawType, $0.rawGender, $0.age]
            },
            record: { row in
                func zone(_ index: Int) -> PAIRecord.Zone {
                    PAIRecord.Zone(pai: row[index], minutes: row[index + 1], limit: row[index + 2])
                }
                return PAIRecord(
                    time: row[0], version: row[2], utcOffset: row[1], activityScores: try JSON.decode(row[3]),
                    nextActivityScores: try JSON.decode(row[4]), low: zone(5), medium: zone(8), high: zone(11),
                    daily: row[14], total: row[15], restingHeartRate: row[16], maxHeartRate: row[17],
                    rawIndex: row[18], rawType: row[19], rawGender: row[20], age: row[21])
            })
    }
}
