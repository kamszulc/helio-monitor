import Foundation
import HelioProtocol
import HelioStore

/// The files a Zepp account export consists of, read into what the database can take.
///
/// Zepp does not describe the format. The columns are those people who got an export have published;
/// it was not checked against a real export. So a file is known by its columns and not by its name,
/// and whatever is not understood is left out and counted, never guessed.
public struct ZeppExport: Equatable, Sendable {
    public let history: ImportedHistory
    /// Rows of known files that could not be read or hold an impossible time.
    public let skippedRows: Int
    /// CSV files with unknown columns, or that cannot be opened, by name.
    public let unknownFiles: [String]
    /// CSV files whose content the app has no use for, such as weight.
    public let unusedFiles: [String]
    /// ZIP files among the chosen ones. The app does not open them.
    public let archives: [String]

    public init(
        history: ImportedHistory, skippedRows: Int = 0, unknownFiles: [String] = [], unusedFiles: [String] = [],
        archives: [String] = []
    ) {
        self.history = history
        self.skippedRows = skippedRows
        self.unknownFiles = unknownFiles
        self.unusedFiles = unusedFiles
        self.archives = archives
    }

    /// Reads files and everything inside folders. Cancelling the task stops it.
    ///
    /// - Parameters:
    ///   - timeZone: Where the export was made. Zepp gives heart rate and stages of sleep in local time without saying
    ///     of which zone.
    ///   - now: Whatever is later is not real.
    @concurrent public static func read(
        _ urls: [URL], timeZone: TimeZone = .current, now: Date = .now
    ) async throws -> ZeppExport {
        let files = urls.flatMap(files)
        var parser = ZeppParser(timeZone: timeZone, now: Int(now.timeIntervalSince1970))
        for file in files where file.pathExtension.lowercased() == "csv" {
            try Task.checkCancellation()
            try parser.read(try? contents(of: file), name: file.lastPathComponent)
        }
        return try parser.finish(
            archives: files.filter { $0.pathExtension.lowercased() == "zip" }.map(\.lastPathComponent))
    }

    /// In a stable order, so that the same files always give the same result.
    private static func files(_ url: URL) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
        let inside = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return (inside?.compactMap { $0 as? URL } ?? []).sorted { $0.path < $1.path }
    }

    /// Waits for a file that is still in iCloud.
    private static func contents(of file: URL) throws -> Data {
        var data: Result<Data, any Error>?
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &failure) { url in
            data = Result { try Data(contentsOf: url, options: .mappedIfSafe) }
        }
        if let failure { throw failure }
        guard let data else { throw CocoaError(.fileReadUnknown) }
        return try data.get()
    }
}

private struct ZeppParser {
    private struct Minute {
        var sum = 0
        var count = 0
        var steps: Int?
        /// A better source has already said the heart rate.
        var rank = 0
    }

    private struct Night {
        let day: CalendarDay
        let start: Int
        let end: Int
        let deep: Int?
        let light: Int?
        let rem: Int?
        let awake: Int?
        var duration: Int { end - start }
    }

    private enum Table {
        case workouts, nights, stages, heartRate, readings, minuteSteps, days
        /// Known, but nothing in it is used.
        case unused

        init?(_ header: Set<String>) {
            func has(_ names: String...) -> Bool { header.isSuperset(of: names) }
            if has("type", "starttime", "sporttime") {
                self = .workouts
            } else if has("date", "start", "stop", "deepsleeptime") || has("date", "start", "stop", "shallowsleeptime")
            {
                self = .nights
            } else if has("date", "time", "stage") {
                self = .stages
            } else if has("date", "time", "heartrate") {
                self = .heartRate
            } else if has("time", "heartrate") {
                self = .readings
            } else if has("date", "time", "steps") {
                self = .minuteSteps
            } else if has("date", "start", "stop", "steps") || has("time", "weight") || has("date", "time", "waist") {
                self = .unused
            } else if has("date", "steps"), !has("time"), !has("start") {
                self = .days
            } else {
                return nil
            }
        }
    }

    /// 2010: there was no Zepp or Mi Fit before.
    private static let earliest = 1_262_304_000
    private static let heartRates = 30...220
    private static let longestWorkout = 2 * 86_400
    private static let longestSleep = 86_400
    /// How well the times of the stages may differ from the length of the night. Beyond it the numbers are not the
    /// minutes they are taken for.
    private static let stageShare = 0.5...1.1

    private var time: ZeppTime
    private let now: Int
    private var workouts: [Int: ImportedWorkout] = [:]
    private var nights: [CalendarDay: [Night]] = [:]
    /// By the day the night belongs to and the second of the day.
    private var stages: [CalendarDay: [(clock: Int, kind: SleepStage.Kind, heartRate: Int?)]] = [:]
    private var minutes: [Int: Minute] = [:]
    private var dailySteps: [CalendarDay: Int] = [:]
    private var skipped = 0
    private var unknown: [String] = []
    private var unused: [String] = []

    init(timeZone: TimeZone, now: Int) {
        time = ZeppTime(timeZone: timeZone)
        self.now = now
    }

    private func isPossible(_ moment: Int) -> Bool { moment >= Self.earliest && moment <= now }

    // MARK: - Files

    mutating func read(_ data: Data?, name: String) throws {
        guard let data, var reader = CSVReader(data), let table = Table(Set(reader.header)) else {
            unknown.append(name)
            return
        }
        if case .unused = table {
            unused.append(name)
            return
        }
        let columns = Dictionary(reader.header.enumerated().map { ($1, $0) }) { first, _ in first }
        // Zepp writes naps as JSON that can fall apart into more fields. That only matters when others come after it.
        let isTailOpen = reader.header.last == "naps"
        var seen: [CalendarDay: Set<Int>] = [:]
        var count = 0
        while let fields = reader.next() {
            count += 1
            if count.isMultiple(of: 1000) { try Task.checkCancellation() }
            guard fields.count <= reader.header.count || isTailOpen else {
                skipped += 1
                continue
            }
            let row = Row(fields: fields, columns: columns)
            let isRead =
                switch table {
                case .workouts: readWorkout(row)
                case .nights: readNight(row)
                case .stages: readStage(row, &seen)
                case .heartRate: readHeartRate(row, &seen)
                case .readings: readReading(row)
                case .minuteSteps: readSteps(row, &seen)
                case .days: readDay(row)
                case .unused: true
                }
            if !isRead { skipped += 1 }
        }
    }

    private struct Row {
        let fields: [String]
        let columns: [String: Int]

        /// Nil when it is empty or "null", or when the row or the file does not have it.
        subscript(_ name: String) -> String? {
            guard let index = columns[name], fields.indices.contains(index) else { return nil }
            let text = fields[index]
            return ["", "null", "nil", "nan", "--"].contains(text.lowercased()) ? nil : text
        }

        /// Not negative. Also with a decimal comma.
        func number(_ name: String) -> Double? {
            self[name].flatMap { Double($0) ?? Double($0.replacing(",", with: ".")) }
                .flatMap { $0.isFinite && $0 >= 0 && $0 < 1e9 ? $0 : nil }
        }

        func integer(_ name: String) -> Int? { number(name).map { Int($0.rounded()) } }
        /// A whole number that means "nothing measured" when it is 0.
        func positive(_ name: String) -> Int? { integer(name).flatMap { $0 > 0 ? $0 : nil } }
    }

    // MARK: - Rows. False: not understood.

    private mutating func readWorkout(_ row: Row) -> Bool {
        guard let type = row.integer("type"), let start = row["starttime"].flatMap({ time.moment($0) }),
            isPossible(start), let seconds = row.positive("sporttime"), seconds <= Self.longestWorkout
        else { return false }
        workouts[start] = ImportedWorkout(
            startTime: start, utcOffset: time.utcOffset(at: start), sport: WorkoutSport.id(fromZepp: type),
            seconds: seconds, calories: row.positive("calories"),
            distanceMetres: row.number("distance").flatMap { $0 > 0 ? $0 : nil })
        return true
    }

    private mutating func readNight(_ row: Row) -> Bool {
        guard let day = row["date"].flatMap(ZeppTime.day), let start = row["start"].flatMap({ time.moment($0) }),
            let end = row["stop"].flatMap({ time.moment($0) })
        else { return false }
        // A day without sleep still has a row.
        if start == end { return true }
        guard isPossible(start), isPossible(end), start < end, end - start <= Self.longestSleep else { return false }
        var parts = [row.positive("deepsleeptime"), row.positive("shallowsleeptime"), row.positive("remtime")]
        var awake = row.integer("waketime")
        let sum = (parts + [awake]).compactMap(\.self).reduce(0, +)
        if !Self.stageShare.contains(Double(sum) * 60 / Double(end - start)) {
            parts = [nil, nil, nil]
            awake = nil
        }
        let night = Night(
            day: day, start: start, end: end, deep: parts[0], light: parts[1], rem: parts[2], awake: awake)
        if nights[day, default: []].contains(where: { $0.start < end && $0.end > start }) { return true }
        nights[day, default: []].append(night)
        return true
    }

    private mutating func readStage(_ row: Row, _ seen: inout [CalendarDay: Set<Int>]) -> Bool {
        let kinds: [String: SleepStage.Kind] = [
            "light": .light, "deep": .deep, "rem": .rem, "wake": .awake, "awake": .awake,
        ]
        guard let day = row["date"].flatMap(ZeppTime.day), let clock = row["time"].flatMap({ ZeppTime.clock($0) }),
            let kind = row["stage"].flatMap({ kinds[$0.lowercased()] })
        else { return false }
        // The same minutes can be in the file again; the first ones count.
        guard seen[day, default: []].insert(clock).inserted else { return true }
        stages[day, default: []].append((clock, kind, row.positive("hr")))
        return true
    }

    private mutating func readHeartRate(_ row: Row, _ seen: inout [CalendarDay: Set<Int>]) -> Bool {
        guard let start = minute(row, &seen) else { return false }
        guard let bpm = row.positive("heartrate") else { return true }
        return add(bpm, at: start, rank: 3)
    }

    /// Measured by hand, so without a place in the rhythm of the others.
    private mutating func readReading(_ row: Row) -> Bool {
        guard let moment = row["time"].flatMap({ time.moment($0) }), isPossible(moment) else { return false }
        guard let bpm = row.positive("heartrate") else { return true }
        return add(bpm, at: moment / 60 * 60, rank: 1)
    }

    private mutating func readSteps(_ row: Row, _ seen: inout [CalendarDay: Set<Int>]) -> Bool {
        guard let start = minute(row, &seen) else { return false }
        if let steps = row.integer("steps") { minutes[start, default: Minute()].steps = steps }
        return true
    }

    private mutating func readDay(_ row: Row) -> Bool {
        guard let day = row["date"].flatMap(ZeppTime.day), let noon = time.local(day, 12 * 3600),
            isPossible(noon - 43_200)
        else { return false }
        // Days without the strap have zeros everywhere.
        if let steps = row.positive("steps") { dailySteps[day] = max(steps, dailySteps[day] ?? 0) }
        return true
    }

    /// The beginning of the minute of a row with a local date and time.
    private mutating func minute(_ row: Row, _ seen: inout [CalendarDay: Set<Int>]) -> Int? {
        guard let day = row["date"].flatMap(ZeppTime.day), let clock = row["time"].flatMap({ ZeppTime.clock($0) })
        else { return nil }
        // The hour that comes twice in autumn is there twice too.
        let isSecond = !seen[day, default: []].insert(clock).inserted
        guard let moment = time.local(day, clock, isSecond: isSecond), isPossible(moment) else { return nil }
        return moment / 60 * 60
    }

    private mutating func add(_ bpm: Int, at start: Int, rank: Int) -> Bool {
        guard Self.heartRates.contains(bpm) else { return false }
        var minute = minutes[start] ?? Minute()
        if rank > minute.rank { (minute.sum, minute.count, minute.rank) = (0, 0, rank) }
        if rank == minute.rank {
            minute.sum += bpm
            minute.count += 1
        }
        minutes[start] = minute
        return true
    }

    // MARK: - The result

    mutating func finish(archives: [String]) throws -> ZeppExport {
        var records: [SleepRecord] = []
        for (day, found) in nights { records.append(record(day, found)) }
        // Stages of a night whose times are not in the export.
        for (day, rows) in stages where nights[day] == nil { skipped += rows.count }
        try Task.checkCancellation()
        var imported: [ImportedMinute] = []
        imported.reserveCapacity(minutes.count)
        for (start, minute) in minutes where minute.count > 0 || minute.steps != nil {
            imported.append(
                ImportedMinute(
                    time: start, utcOffset: time.utcOffset(at: start),
                    heartRate: minute.count == 0
                        ? nil : Int((Double(minute.sum) / Double(minute.count)).rounded()), steps: minute.steps))
        }
        return ZeppExport(
            history: ImportedHistory(
                workouts: workouts.values.sorted { $0.startTime < $1.startTime },
                nights: records.sorted { $0.day < $1.day }, minutes: imported.sorted { $0.time < $1.time },
                dailySteps: dailySteps),
            skippedRows: skipped, unknownFiles: unknown, unusedFiles: unused, archives: archives)
    }

    /// The longest sleep of a day is its night, the others are naps.
    private mutating func record(_ day: CalendarDay, _ found: [Night]) -> SleepRecord {
        let night = found.max { $0.duration < $1.duration } ?? found[0]
        let stages = stages(of: night)
        let naps = found.filter { $0.start != night.start }.sorted { $0.start < $1.start }
        return SleepRecord(
            // Like the strap: written when the night was over, local midnight.
            time: night.end, day: day, belongTime: time.local(day, 0) ?? day.number * 86_400, version: 0,
            mainSleep: SleepRecord.MainSleep(
                start: night.start, end: night.end, onBed: nil, offBed: nil, stages: stages, averageHeartRate: nil,
                score: nil, remMinutes: night.rem, lightMinutes: night.light, deepMinutes: night.deep,
                awakeMinutes: night.awake),
            naps: naps.map { SleepRecord.Nap(stages: [], start: $0.start, end: $0.end) })
    }

    private mutating func stages(of night: Night) -> [SleepStage] {
        var kinds: [Int: SleepStage.Kind] = [:]
        for row in stages[night.day] ?? [] {
            // The date is the morning's, also for the minutes before midnight.
            let moments = [night.day, CalendarDay(number: night.day.number - 1)].flatMap { day in
                [time.local(day, row.clock), time.local(day, row.clock, isSecond: true)].compactMap(\.self)
            }
            let start = night.start / 60 * 60
            guard let moment = moments.first(where: { $0 >= start && $0 < night.end }) else {
                skipped += 1
                continue
            }
            guard kinds[moment] == nil else { continue }
            kinds[moment] = row.kind
            if let bpm = row.heartRate { _ = add(bpm, at: moment, rank: 2) }
        }
        var stages: [SleepStage] = []
        for (minute, kind) in kinds.sorted(by: { $0.key < $1.key }) {
            let end = min(minute + 60, night.end)
            if let last = stages.last, last.kind == kind, last.end == minute {
                stages[stages.count - 1] = SleepStage(kind: kind, start: last.start, end: end)
            } else {
                stages.append(SleepStage(kind: kind, start: max(minute, night.start), end: end))
            }
        }
        return stages
    }
}
