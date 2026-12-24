import Foundation
import HelioAnalytics
import HelioDemo
import HelioLanguage
import HelioProtocol
import HelioStore
import MapKit
import SwiftUI
import Testing

@testable import HelioMonitor

/// The texts of the workouts and the places in English.
struct WorkoutLanguageTests {
    @Test(.language(.polish)) func polishPluralsOfTheWorkouts() {
        #expect(
            [1, 2, 5].map { localized(.Workout.gaps(count: $0, time: "2:14")) }
                == ["1 przerwa, razem 2:14", "2 przerwy, razem 2:14", "5 przerw, razem 2:14"])
        #expect(localized(.Workout.totalNoteTime(number: "1", count: 2)) == "Czas z 1 z 2 treningów; reszta go nie ma.")
    }

    @Test(.language(.english)) func englishPluralsOfTheWorkouts() {
        #expect(localized(.Workout.gaps(count: 1, time: "2:14")) == "1 gap, 2:14 in total")
        #expect(localized(.Workout.gaps(count: 2, time: "2:14")) == "2 gaps, 2:14 in total")
        #expect(
            localized(.Workout.totalNoteTime(number: "0", count: 1)) == "Time from 0 of 1 workout; the rest have none.")
        #expect(
            localized(.Workout.totalNoteCalories(number: "3", count: 5))
                == "Calories from 3 of 5 workouts; the rest have none.")
        #expect(WorkoutText.listHint(unnamed: 1).hasPrefix("1 workout has no type."))
        #expect(WorkoutText.listHint(unnamed: 3).hasPrefix("3 workouts have no type."))
        #expect(WorkoutText.listNote(hidden: 1)!.hasPrefix("Hidden: 1 strap record, because"))
        #expect(WorkoutText.listNote(hidden: 2)!.contains("2 strap records, because they are movement shorter than 15"))
    }

    @Test(.language(.english)) func englishDurationsAndZones() {
        #expect(WorkoutText.spokenClock(3725) == "1 hour 2 minutes 5 seconds")
        #expect(WorkoutText.spokenClock(0) == "0 seconds")
        #expect(WorkoutText.average(nil) == "no heart rate")
        #expect(WorkoutTotals.duration(3900) == "1 h 5 min")
        #expect(WorkoutText.distance(5240) == "5.2 km")
        let maximum = MaximumHeartRate(tested: 180)!
        #expect(ZoneRung.below.title == "Below zones")
        #expect(ZoneRung.three.title == "Zone 3")
        #expect(ZoneRung.below.summary(maximum: maximum).hasPrefix("Below zones, easy, up to "))
        #expect(ZoneRung.three.summary(maximum: maximum).hasPrefix("Moderate, "))
        #expect(ZoneRung.three.summary(maximum: maximum).contains(" to "))
        #expect(ZoneRung.five.limits(maximum: maximum).hasPrefix("from "))
        #expect(WorkoutText.kindSource(.init(.gym, .place), place: "Club") == "Type from the place “Club”.")
    }

    @Test(.language(.english)) func englishHoursAndDates() {
        let rule = HourRule(id: UUID(), start: 13 * 60 + 30, end: 15 * 60 + 15, kind: .gym, name: "Club")
        // The system puts a narrow no-break space before PM.
        #expect(rule.hours.replacing("\u{202F}", with: " ") == "1:30 PM–3:15 PM")
        #expect(rule.subtitle == "Gym, Club")
        let date = Date(timeIntervalSince1970: 1_796_892_060)
        let day = date.formatted(Wording.dateStyle(.gmt).day().month(.wide).year())
        #expect(day == "December 10, 2026")
        #expect(localized(.Places.hoursNoteBefore(date: day)).contains("workouts before December 10, 2026 when"))
    }

    @Test func theAddressIsSearchedInTheCountryOfThePhoneFirst() throws {
        let poland = try #require(AppleAddressLookup.searchRegion(of: .poland))
        #expect(poland.center.latitude == 52 && poland.span.longitudeDelta == 11)
        #expect(try #require(AppleAddressLookup.searchRegion(of: .unitedStates)).center.longitude < -60)
        #expect(AppleAddressLookup.searchRegion(of: Locale.Region("ZZ")) == nil)
        #expect(AppleAddressLookup.searchRegion(of: nil) == nil)
    }

    /// English words are not as long as the Polish ones, so they are laid out once more.
    @MainActor @Test(.language(.english), .timeLimit(.minutes(2))) func englishScreensFit() async throws {
        let data = try await AppData.demo(DemoData(.goodNight, now: DemoLaunch.now()))
        let history = try await WorkoutHistory.load(from: data)
        let entry = try #require(history.entries.first)
        let record = try await WorkoutRecord.load(entry, from: data.database)
        let newest = CalendarPeriod(.month, containing: entry.day)
        let views: [(String, AnyView)] = [
            ("list", AnyView(WorkoutList(history: history, now: data.now))),
            (
                "summary",
                AnyView(
                    WorkoutSummaryCard(
                        entries: history.entries, period: newest, choice: .constant(nil),
                        company: .constant(.partner)))
            ),
            ("record", AnyView(WorkoutRecordView(entry: entry, record: record))),
            (
                "header",
                AnyView(WorkoutHeader(entry: entry, setKind: { _ in }, setCompany: { _ in }, changeTime: {}))
            ),
            ("company", AnyView(CompanyRow(company: nil) { _ in })),
            ("kind", AnyView(KindRow(kind: nil, detail: localized(.Workout.kindNext)) { _ in })),
        ]
        for width in [375, 440] as [CGFloat] {
            let room = width - 2 * DS.Spacing.screen
            for size in [DynamicTypeSize.large, .accessibility5] {
                for (name, view) in views {
                    let content = view.dynamicTypeSize(size).frame(maxWidth: .infinity)
                    let fitted = UIHostingController(rootView: content)
                        .sizeThatFits(in: CGSize(width: room, height: 20_000))
                    #expect(fitted.width <= room + 0.5, "\(name) \(width) \(size)")
                }
            }
        }
    }
}
