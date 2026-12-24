import Foundation
import GRDB
import HelioLanguage
import HelioProtocol

/// The look of the exported files: what Numbers and Excel expect in the region of the app's language. In Polish a
/// decimal comma and semicolons; in English it depends on the region of the phone.
enum CSVFormat {
    static var decimalPoint: String { Language.current.locale.decimalSeparator == "," ? "," : "." }
    static var separator: String { decimalPoint == "," ? ";" : "," }
    /// Without the mark Excel does not recognise UTF-8.
    static let start = "\u{FEFF}"
    static let lineEnd = "\r\n"

    static func field(_ value: DatabaseValue) -> String {
        switch value.storage {
        case .null, .blob: ""
        case .int64(let number): String(number)
        case .double(let number): String(number).replacing(".", with: decimalPoint)
        case .string(let text): quoted(text)
        }
    }

    static func quoted(_ text: String) -> String {
        guard text.contains(where: { separator.contains($0) || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacing("\"", with: "\"\"") + "\""
    }
}

/// A field of a table that does not come straight from the database.
public enum CSVValue: Equatable, Sendable {
    case text(String)
    case number(Double)
    /// Not measured: an empty field, never 0.
    case missing

    var text: String {
        switch self {
        case .text(let text): CSVFormat.quoted(text)
        case .number(let number):
            CSVFormat.field((Int(exactly: number)?.databaseValue ?? number.databaseValue))
        case .missing: ""
        }
    }
}

/// A CSV file that only this app can read, and only while the phone is unlocked.
public final class CSVFile {
    private let handle: FileHandle
    private var text = CSVFormat.start
    /// Added to every row, so the rows cannot be mistaken for something else once they are sorted or copied.
    private let mark: String?

    /// - Parameter mark: For made-up data: what to say about it in the last column of every row.
    public init(_ url: URL, header: [String], mark: String? = nil) throws {
        try? FileManager.default.removeItem(at: url)
        guard
            FileManager.default.createFile(
                atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete])
        else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url]) }
        handle = try FileHandle(forWritingTo: url)
        self.mark = mark
        try append(header.map(CSVFormat.quoted), last: localized(.Store.columnMark))
    }

    public func append(_ row: [CSVValue]) throws { try append(row.map(\.text), last: mark) }

    func append(_ fields: [String], last: String?) throws {
        let last = mark == nil ? [] : [last].compactMap(\.self).map(CSVFormat.quoted)
        text += (fields + last).joined(separator: CSVFormat.separator) + CSVFormat.lineEnd
        if text.utf8.count > 1 << 16 { try flush() }
    }

    func append(_ row: Row) throws { try append(row.databaseValues.map(CSVFormat.field), last: mark) }

    /// Writes what is left. Without it the end of the file is missing.
    public func close() throws {
        try flush()
        try handle.close()
    }

    private func flush() throws {
        try handle.write(contentsOf: Data(text.utf8))
        text = ""
    }
}

/// One kind of data as a table for people.
public enum CSVTable: CaseIterable, Sendable {
    case minutes
    case minuteDetails
    case heartRate
    case hrvRMSSD
    case hrvSDNN
    case restingHeartRate
    case restingHeartRateRealtime
    case dailyMaxHeartRate
    case spo2
    case sleepSpO2
    case stress
    case skinTemperature
    case breathRate
    case pai
    case sleep
    case sleepStages
    case workouts
    case workoutHeartRate
    case phoneWorkouts
    case phoneWorkoutHeartRate

    /// In the language of the app, like everything inside the file.
    public var fileName: String {
        let name: LocalizedStringResource =
            switch self {
            case .minutes: .Store.fileMinutes
            case .minuteDetails: .Store.fileMinuteDetails
            case .heartRate: .Store.fileHeartRate
            case .hrvRMSSD: .Store.fileHrvRMSSD
            case .hrvSDNN: .Store.fileHrvSDNN
            case .restingHeartRate: .Store.fileRestingHeartRate
            case .restingHeartRateRealtime: .Store.fileRestingHeartRateRealtime
            case .dailyMaxHeartRate: .Store.fileDailyMaxHeartRate
            case .spo2: .Store.fileSpo2
            case .sleepSpO2: .Store.fileSleepSpO2
            case .stress: .Store.fileStress
            case .skinTemperature: .Store.fileSkinTemperature
            case .breathRate: .Store.fileBreathRate
            case .pai: .Store.filePai
            case .sleep: .Store.fileSleep
            case .sleepStages: .Store.fileSleepStages
            case .workouts: .Store.fileWorkouts
            case .workoutHeartRate: .Store.fileWorkoutHeartRate
            case .phoneWorkouts: .Store.filePhoneWorkouts
            case .phoneWorkoutHeartRate: .Store.filePhoneWorkoutHeartRate
            }
        return "\(localized(name)).csv"
    }

    /// Column names are the headings.
    fileprivate var sql: String {
        switch self {
        case .minutes:
            Self.series(
                "activity_minute",
                """
                heart_rate AS \(Self.name(.Store.columnHeartRate)), steps AS \(Self.name(.Store.columnSteps)), intensity AS \(Self.name(.Store.columnIntensity)),
                iif(is_imported, NULL, raw_mode) AS \(Self.name(.Store.columnMode)), iif(is_imported, 'Zepp', \(Self.literal(.Store.valueStrap))) AS \(Self.name(.Store.columnSource))
                """)
        case .minuteDetails:
            Self.series(
                "activity_detail_minute",
                """
                steps AS \(Self.name(.Store.columnSteps)), calories AS \(Self.name(.Store.columnCalories)), distance_cm AS \(Self.name(.Store.columnDistanceCm)), floors AS \(Self.name(.Store.columnFloors)),
                walk_duration AS \(Self.name(.Store.columnWalk)), run_duration AS \(Self.name(.Store.columnRun)),
                stand_duration AS \(Self.name(.Store.columnStand)), sit_duration AS \(Self.name(.Store.columnSit)),
                fat_burn_duration AS \(Self.name(.Store.columnFatBurn))
                """)
        case .heartRate: Self.series("heart_rate", "heart_rate AS \(Self.name(.Store.columnHeartRate))")
        case .hrvRMSSD: Self.series("hrv_rmssd", "milliseconds AS \(Self.name(.Store.columnRmssd))")
        case .hrvSDNN: Self.series("hrv_sdnn", "milliseconds AS \(Self.name(.Store.columnSdnn))")
        case .restingHeartRate:
            Self.series("resting_heart_rate", "heart_rate AS \(Self.name(.Store.columnRestingHeartRate))")
        case .restingHeartRateRealtime:
            Self.series(
                "resting_heart_rate_realtime",
                "heart_rate AS \(Self.name(.Store.columnRestingHeartRate)), baseline AS \(Self.name(.Store.columnBaseline))"
            )
        case .dailyMaxHeartRate:
            Self.series("daily_max_heart_rate", "heart_rate AS \(Self.name(.Store.columnMaximumHeartRate))")
        case .spo2:
            Self.series(
                "spo2",
                "percent AS \(Self.name(.Store.columnSpo2)), iif(is_automatic, \(Self.literal(.Store.valueYes)), \(Self.literal(.Store.valueNo))) AS \(Self.name(.Store.columnAutomatic))"
            )
        case .sleepSpO2: Self.series("sleep_spo2", "percent AS \(Self.name(.Store.columnSpo2))")
        case .stress:
            Self.series(
                "stress",
                "stress AS \(Self.name(.Store.columnStress)), iif(is_all_day, \(Self.literal(.Store.valueYes)), \(Self.literal(.Store.valueNo))) AS \(Self.name(.Store.columnContinuous))"
            )
        case .skinTemperature:
            Self.series(
                "skin_temperature",
                "skin_celsius AS \(Self.name(.Store.columnSkinTemperature)), ambient_celsius AS \(Self.name(.Store.columnAmbientTemperature))"
            )
        case .breathRate: Self.series("breath_rate", "breaths_per_minute AS \(Self.name(.Store.columnBreathing))")
        case .pai:
            Self.series(
                "pai",
                """
                daily AS \(Self.name(.Store.columnPaiDay)), total AS \(Self.name(.Store.columnPaiTotal)),
                low_minutes AS \(Self.name(.Store.columnZoneLow)), medium_minutes AS \(Self.name(.Store.columnZoneMedium)),
                high_minutes AS \(Self.name(.Store.columnZoneHigh))
                """)
        case .sleep:
            """
            SELECT day AS \(Self.name(.Store.columnDay)), \(Self.times("start_time", .Store.timeFellAsleep)), \(Self.times("end_time", .Store.timeWokeUp)),
                \(Self.offset), score AS \(Self.name(.Store.columnStrapScore)), deep_minutes AS \(Self.name(.Store.columnDeep)),
                light_minutes AS \(Self.name(.Store.columnLight)), rem_minutes AS \(Self.name(.Store.columnRem)), awake_minutes AS \(Self.name(.Store.columnAwake)),
                average_heart_rate AS \(Self.name(.Store.columnAverageHeartRate)), iif(is_imported, 'Zepp', \(Self.literal(.Store.valueStrap))) AS \(Self.name(.Store.columnSource))
            FROM sleep_day WHERE day BETWEEN :firstDay AND :lastDay ORDER BY day
            """
        case .sleepStages:
            """
            SELECT day AS \(Self.name(.Store.columnDay)), iif(nap = 0, \(Self.literal(.Store.valueMainSleep)), \(Self.literal(.Store.valueNap)) || ' ' || nap) AS \(Self.name(.Store.columnSleep)),
                CASE kind WHEN 4 THEN \(Self.literal(.Store.valueLightStage)) WHEN 5 THEN \(Self.literal(.Store.valueDeepStage)) WHEN 7 THEN \(Self.literal(.Store.valueAwakeStage))
                    WHEN 8 THEN \(Self.literal(.Store.valueRemStage)) END
                    AS \(Self.name(.Store.columnStage)),
                \(Self.times("s.start_time", .Store.timeStart)), \(Self.times("s.end_time", .Store.timeEnd)), \(Self.offset)
            FROM sleep_stage s JOIN sleep_day USING (day)
            WHERE day BETWEEN :firstDay AND :lastDay ORDER BY day, nap, position
            """
        case .workouts:
            """
            SELECT \(Self.times("workout.start_time", .Store.timeStart)), \(Self.offset),
                \(Self.edits(of: "workout", isPhone: false, sport: "sport_type")),
                sport_name(sport_type) AS \(Self.name(.Store.columnSport)), total_seconds AS \(Self.name(.Store.columnDuration)), exercise_seconds AS \(Self.name(.Store.columnMovingTime)),
                average_heart_rate AS \(Self.name(.Store.columnAverageHeartRate)), maximum_heart_rate AS \(Self.name(.Store.columnHighestHeartRate)),
                minimum_heart_rate AS \(Self.name(.Store.columnLowestHeartRate)), calories AS \(Self.name(.Store.columnCalories)), steps AS \(Self.name(.Store.columnSteps)),
                aerobic_effect AS \(Self.name(.Store.columnAerobicEffect)), anaerobic_effect AS \(Self.name(.Store.columnAnaerobicEffect)),
                training_load AS \(Self.name(.Store.columnLoad)), vo2_max AS \(Self.name(.Store.columnMaxOxygen)),
                distance_m AS \(Self.name(.Store.columnDistanceM)), iif(is_imported, 'Zepp', \(Self.literal(.Store.valueStrap))) AS \(Self.name(.Store.columnRecordingSource))
            FROM workout \(WorkoutEdits.joinWindow(of: "workout", isPhone: false))
            WHERE (workout.start_time + utc_offset) / 86400 BETWEEN :first AND :last
                AND workout.start_time NOT IN (SELECT start_time FROM deleted_workout)
            ORDER BY workout.start_time
            """
        case .workoutHeartRate:
            """
            SELECT \(Self.times("start_time", .Store.timeWorkoutStart)),
                \(Self.times("time_ms / 1000", .Store.timeTime)), \(Self.offset), bpm AS \(Self.name(.Store.columnHeartRate))
            FROM workout JOIN workout_heart_rate ON workout_start = start_time
            WHERE (start_time + utc_offset) / 86400 BETWEEN :first AND :last
                AND start_time NOT IN (SELECT start_time FROM deleted_workout)
            ORDER BY workout_start, position
            """
        case .phoneWorkouts:
            """
            SELECT \(Self.times("phone_workout.start_time", .Store.timeStart)), \(Self.times("end_time", .Store.timeEnd)),
                \(Self.offset), \(Self.edits(of: "phone_workout", isPhone: true, sport: "NULL")),
                (SELECT ifnull(sum(json_extract(value, '$[1]') - json_extract(value, '$[0]')), 0)
                    FROM json_each(pauses)) AS \(Self.name(.Store.columnPauses)),
                max_heart_rate AS \(Self.name(.Store.columnZoneMaximum)),
                battery_start AS \(Self.name(.Store.columnBatteryStart)), battery_end AS \(Self.name(.Store.columnBatteryEnd))
            FROM phone_workout \(WorkoutEdits.joinWindow(of: "phone_workout", isPhone: true))
            WHERE end_time IS NOT NULL AND (phone_workout.start_time + utc_offset) / 86400 BETWEEN :first AND :last
            ORDER BY phone_workout.start_time
            """
        case .phoneWorkoutHeartRate:
            """
            SELECT \(Self.times("start_time", .Store.timeWorkoutStart)), \(Self.times("time", .Store.timeTime)), \(Self.offset),
                bpm AS \(Self.name(.Store.columnHeartRate))
            FROM phone_workout JOIN phone_workout_heart_rate ON workout_start = start_time
            WHERE (start_time + utc_offset) / 86400 BETWEEN :first AND :last ORDER BY workout_start, time
            """
        }
    }

    private static var offset: String { "utc_offset / 60 AS \(name(.Store.columnUtcOffset))" }

    /// What was said about a workout besides the recording. The times are the ones the user cut it to.
    private static func edits(of table: String, isPhone: Bool, sport: String) -> String {
        let labels = WorkoutEdits.labels(of: table, isPhone: isPhone)
        let format = "'%Y-%m-%d %H:%M:%S'"
        return """
            kind_name(\(labels), \(sport)) AS \(Self.name(.Store.columnKind)), kind_source(\(labels), \(sport)) AS \(Self.name(.Store.columnKindSource)),
            strftime(\(format), window_start + utc_offset, 'unixepoch') AS \(Self.name(.Store.columnTrimmedStart)),
            strftime(\(format), window_end + utc_offset, 'unixepoch') AS \(Self.name(.Store.columnTrimmedEnd)),
            company_name(\(isPhone ? WorkoutEdits.company(of: table, isPhone: true) : strapCompany)) AS \(Self.name(.Store.columnCompany))
            """
    }

    /// The mark of the phone workout it was a part of comes first, as on the list: two recordings are one workout when
    /// they share half of the shorter one.
    private static let strapCompany = """
        coalesce((SELECT company FROM (
            SELECT c.company, min(p.end_time, workout.start_time + max(1, ifnull(total_seconds, 1)))
                    - max(p.start_time, workout.start_time) AS shared,
                min(p.end_time - p.start_time, max(1, ifnull(total_seconds, 1))) AS shorter
            FROM phone_workout p LEFT JOIN workout_company c ON c.is_phone = 1 AND c.start_time = p.start_time
            WHERE p.end_time > workout.start_time
                AND p.start_time < workout.start_time + max(1, ifnull(total_seconds, 1))
            ORDER BY shared DESC LIMIT 1
        ) WHERE 2 * shared >= shorter), \(WorkoutEdits.company(of: "workout", isPhone: false)))
        """

    private static func times(_ column: String, _ title: LocalizedStringResource) -> String {
        let format = "'%Y-%m-%d %H:%M:%S'"
        let title = localized(title)
        return """
            strftime(\(format), \(column), 'unixepoch') AS \(Self.quotedName(localized(.Store.timeUtc(title: title)))),
            strftime(\(format), \(column) + utc_offset, 'unixepoch') AS \(Self.quotedName(localized(.Store.timeLocal(title: title))))
            """
    }

    private static func name(_ text: LocalizedStringResource) -> String { quotedName(localized(text)) }

    private static func quotedName(_ text: String) -> String { "\"" + text.replacing("\"", with: "\"\"") + "\"" }

    private static func literal(_ text: LocalizedStringResource) -> String {
        "'" + localized(text).replacing("'", with: "''") + "'"
    }

    private static func series(_ table: String, _ columns: String) -> String {
        """
        SELECT \(times("time", .Store.timeTime)), \(offset), \(columns) FROM \(table)
        WHERE time >= :first * 86400 - 14 * 3600 AND time < (:last + 1) * 86400 + 12 * 3600
            AND (time + utc_offset) / 86400 BETWEEN :first AND :last
        ORDER BY time
        """
    }
}

extension HelioDatabase {
    /// Writes one CSV file per table into `folder` and returns the files. Tables without data are left out.
    /// The files hold private health data in the clear: delete them once they are shared.
    ///
    /// - Parameters:
    ///   - days: Local days; nil for everything.
    ///   - prefix: Goes before every file name.
    ///   - mark: For made-up data: see `CSVFile`.
    public func exportCSV(
        _ tables: [CSVTable] = CSVTable.allCases, in days: ClosedRange<CalendarDay>? = nil, to folder: URL,
        prefix: String = "", mark: String? = nil
    ) async throws -> [URL] {
        let days =
            days ?? CalendarDay(year: 1970, month: 1, day: 1)...CalendarDay(year: 9999, month: 12, day: 31)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let language = Language.current
        return try await writer.read { db in
            try Language.$current.withValue(language) {
                for function in [Self.sportName, Self.kindName, Self.kindSource, Self.companyName] {
                    db.add(function: function)
                }
                return try tables.compactMap { table in
                    let file = folder.appending(path: prefix + table.fileName)
                    return try Self.write(table, days: days, to: file, mark: mark, in: db) ? file : nil
                }
            }
        }
    }

    private static let sportName = DatabaseFunction("sport_name", argumentCount: 1, pure: true) { values in
        Int.fromDatabaseValue(values[0]).map(WorkoutSport.name(for:))
    }

    private static let kindName = DatabaseFunction("kind_name", argumentCount: 2, pure: true) { values in
        try label(values).map { $0.kind?.title ?? localized(.Store.valueNoKind) }
    }

    private static let kindSource = DatabaseFunction("kind_source", argumentCount: 2, pure: true) { values in
        try label(values)?.source.name
    }

    /// Empty without a mark.
    private static let companyName = DatabaseFunction("company_name", argumentCount: 1, pure: true) { values in
        String.fromDatabaseValue(values[0]).flatMap(WorkoutCompany.init)?.title
    }

    private static func label(_ values: [DatabaseValue]) throws -> WorkoutKindLabel? {
        let sport = Int.fromDatabaseValue(values[1]).flatMap(WorkoutKindLabel.init(sport:))
        return .best(try WorkoutEdits.labels(String.fromDatabaseValue(values[0])) + [sport].compactMap(\.self))
    }

    /// False when there are no rows; then there is no file either.
    private static func write(
        _ table: CSVTable, days: ClosedRange<CalendarDay>, to file: URL, mark: String?, in db: Database
    ) throws -> Bool {
        try? FileManager.default.removeItem(at: file)
        let statement = try db.makeStatement(sql: table.sql)
        let arguments: StatementArguments =
            switch table {
            case .sleep, .sleepStages:
                ["firstDay": days.lowerBound.description, "lastDay": days.upperBound.description]
            default: ["first": days.lowerBound.number, "last": days.upperBound.number]
            }
        let rows = try Row.fetchCursor(statement, arguments: arguments)
        guard let first = try rows.next() else { return false }
        let output = try CSVFile(file, header: Array(statement.columnNames), mark: mark)
        try output.append(first)
        while let row = try rows.next() { try output.append(row) }
        try output.close()
        return true
    }
}
