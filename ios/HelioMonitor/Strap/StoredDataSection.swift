import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioStore
import HelioSync
import SwiftUI

/// Since when there is data in the phone, and that it stays there.
struct StoredData: Equatable {
    let since: CalendarDay
    /// As many as "Trening" lists over all time.
    let workoutCount: Int

    /// Nil before the first measurement.
    static func load(from data: AppData) async throws -> StoredData? {
        guard let first = try await data.database.firstDataDay() else { return nil }
        return StoredData(since: first, workoutCount: try await WorkoutHistory.load(from: data).entries.count)
    }

    /// "10 grudnia 2025", always with the year: how far back is what it is about.
    var sinceText: String { PeriodText.dayOfYear(DayNumber(since)) }
}

struct StoredDataSection: View {
    let stored: StoredData

    var body: some View {
        Section {
            SettingRow(
                localized(.Strap.storedSince), symbol: "calendar", tint: DS.Palette.groupPlain, value: stored.sinceText
            )
            .accessibilityIdentifier("stored-since")
            SettingRow(
                localized(.Strap.storedWorkouts), symbol: "figure.run", tint: DS.Palette.groupPlain,
                value: "\(stored.workoutCount)"
            )
            .accessibilityIdentifier("stored-workouts")
        } footer: {
            Text(localized(.Strap.storedFooter))
                .footnote()
        }
    }
}
