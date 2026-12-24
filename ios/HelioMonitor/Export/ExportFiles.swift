import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// What the user wants in the files.
struct ExportRequest: Equatable, Sendable {
    enum Span: String, CaseIterable, Identifiable {
        case week, month, quarter, all

        var id: Self { self }
        var title: String {
            switch self {
            case .week: localized(.Export.spanWeek)
            case .month: localized(.Export.spanMonth)
            case .quarter: localized(.Export.spanQuarter)
            case .all: localized(.Export.spanAll)
            }
        }
        var days: Int? {
            switch self {
            case .week: 7
            case .month: 30
            case .quarter: 90
            case .all: nil
            }
        }
    }

    var kinds: Set<TrendKind>
    var span: Span

    /// Each file once, whatever the number of measures behind it.
    var tables: [CSVTable] {
        let wanted = Set(kinds.flatMap(\.tables))
        return CSVTable.allCases.filter(wanted.contains)
    }
}

/// CSV files for the share sheet. They hold health data in the clear, so they live only as long as it is open.
/// The auth key is in the Keychain, not in the database, so it cannot get into them.
struct ExportFiles: Identifiable, Sendable {
    let id = UUID()
    let folder: URL
    let urls: [URL]

    static var sampleMark: String { localized(.Export.fileSampleMark) }
    static var samplePrefix: String { localized(.Export.fileSamplePrefix) }
    static var dailyName: String { localized(.Export.fileDaily) }
    static let parent = URL.temporaryDirectory.appending(path: "Export")

    /// What a closed or killed app left behind.
    static func removeAll() { try? FileManager.default.removeItem(at: parent) }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    /// Nil when nothing was measured in that time. Leaves nothing behind when it throws or is cancelled.
    @concurrent static func make(
        _ request: ExportRequest, from data: AppData, timeZone: TimeZone = .current
    ) async throws -> ExportFiles? {
        let folder = parent.appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]
            )
            let now = data.now
            let today = DayClock(timeZone: timeZone).day(of: now)
            let days = request.span.days.map { CalendarDay(today - ($0 - 1))...CalendarDay(today) }
            let prefix = data.isSample ? samplePrefix : ""
            let mark = data.isSample ? sampleMark : nil
            let history = try await TrendHistory.load(
                from: data.database, now: now, shownDays: request.span.days, timeZone: timeZone)
            let daily = folder.appending(path: prefix + dailyName)
            let hasDaily = try writeDaily(history, request, to: daily, mark: mark)
            let raw = try await data.database.exportCSV(
                request.tables, in: days, to: folder, prefix: prefix, mark: mark)
            try Task.checkCancellation()
            let urls = (hasDaily ? [daily] : []) + raw
            guard !urls.isEmpty else {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            return ExportFiles(folder: folder, urls: urls)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// One row per day with the numbers of the charts. False without any value; then there is no file.
    private static func writeDaily(
        _ history: TrendHistory, _ request: ExportRequest, to file: URL, mark: String?
    ) throws -> Bool {
        let all = TrendKind.allCases.filter(request.kinds.contains).map(history.series)
        let shown = request.span.days.map { history.today - ($0 - 1) } ?? DayNumber(rawValue: 0)
        let days = Set(all.flatMap { $0.days(in: shown...history.today) }.filter { $0.value != nil }.map(\.day))
        guard !days.isEmpty else { return false }
        let output = try CSVFile(
            file, header: [localized(.Export.columnDay)] + all.map(\.kind.column) + [localized(.Export.columnPartial)],
            mark: mark)
        for day in days.sorted() {
            let values = all.map { series in
                series.day(day)?.value.map { CSVValue.number(series.kind.exported($0)) } ?? .missing
            }
            let partial = all.filter { $0.day(day)?.isPartial == true }.map(\.kind.title)
            try output.append(
                [.text(CalendarDay(day).description)] + values
                    + [partial.isEmpty ? .missing : .text(partial.joined(separator: ", "))])
        }
        try output.close()
        return true
    }
}
