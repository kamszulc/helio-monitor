import Foundation
import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync

/// Wording for the import from Zepp.
enum ImportText {
    struct Row: Identifiable, Equatable {
        let title: String
        let value: String
        var id: String { title }
    }

    static var steps: [String] {
        [
            localized(.Import.stepRequest),
            localized(.Import.stepUnpack),
            localized(.Import.stepChoose),
        ]
    }

    static var promise: String { localized(.Import.promise) }

    static var rules: String { localized(.Import.rules) }

    /// "12 stycznia 2024 – 3 marca 2025".
    static func range(_ days: ClosedRange<CalendarDay>) -> String {
        let ends = [days.lowerBound, days.upperBound].map { PeriodText.dayOfYear(DayNumber($0)) }
        return days.lowerBound == days.upperBound ? ends[0] : ends.joined(separator: " – ")
    }

    static func added(_ outcome: ImportOutcome) -> [Row] {
        [
            Row(title: localized(.Import.rowWorkouts), value: "\(outcome.workouts.new)"),
            Row(title: localized(.Import.rowNights), value: "\(outcome.nights.new)"),
            Row(title: localized(.Import.rowDays), value: "\(outcome.days.new)"),
        ]
    }

    /// What is in the files and is not added, only when there is any.
    static func leftOut(_ export: ZeppExport, _ outcome: ImportOutcome) -> [Row] {
        [
            (localized(.Import.rowRecorded), parts(outcome, \.recorded)),
            (localized(.Import.rowImported), parts(outcome, \.imported)),
            (
                localized(.Import.rowDeleted),
                outcome.deletedWorkouts > 0 ? workouts(outcome.deletedWorkouts) : ""
            ),
            (
                localized(.Import.rowUnreadable),
                export.skippedRows > 0 ? export.skippedRows.formatted(.number.locale(Wording.locale)) : ""
            ),
            (localized(.Import.rowUnknownFiles), export.unknownFiles.joined(separator: ", ")),
            (localized(.Import.rowUnusedFiles), export.unusedFiles.joined(separator: ", ")),
            (localized(.Import.rowArchives), export.archives.joined(separator: ", ")),
        ].filter { !$0.1.isEmpty }.map { Row(title: $0.0, value: $0.1) }
    }

    /// "3 treningi, 12 nocy, 40 dni".
    private static func parts(_ outcome: ImportOutcome, _ count: KeyPath<ImportOutcome.Count, Int>) -> String {
        [
            (outcome.workouts[keyPath: count], workouts), (outcome.nights[keyPath: count], nights),
            (outcome.days[keyPath: count], days),
        ].filter { $0.0 > 0 }.map { $0.1($0.0) }.joined(separator: ", ")
    }

    private static func workouts(_ count: Int) -> String { localized(.Common.countWorkouts(count: count)) }
    private static func nights(_ count: Int) -> String { localized(.Common.countNights(count: count)) }
    private static func days(_ count: Int) -> String { localized(.Common.countDays(count: count)) }

    /// Why there is nothing to save. Nil: there is.
    static func nothing(_ export: ZeppExport, _ outcome: ImportOutcome) -> (title: String, advice: String)? {
        if outcome.hasChanges { return nil }
        if !export.history.isEmpty {
            return (localized(.Import.nothingNewTitle), localized(.Import.nothingNewAdvice))
        }
        if !export.archives.isEmpty, export.unknownFiles.isEmpty, export.unusedFiles.isEmpty {
            return (localized(.Import.nothingZipTitle), localized(.Import.nothingZipAdvice))
        }
        return (
            localized(.Import.nothingDataTitle),
            localized(.Import.nothingDataAdvice)
        )
    }

    static func totals(_ totals: ImportedTotals) -> [Row] {
        [
            Row(title: localized(.Import.rowPeriod), value: range(totals.range)),
            Row(title: localized(.Import.rowWorkouts), value: "\(totals.workouts)"),
            Row(title: localized(.Import.rowNights), value: "\(totals.nights)"),
            Row(title: localized(.Import.rowDays), value: "\(totals.days)"),
        ]
    }

    static var removal: String { localized(.Import.removal) }
}
