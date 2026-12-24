import HelioLanguage
import SwiftUI

/// The five sections of the app, on real or on sample data.
struct MainTabs: View {
    enum Section: String {
        case today = "dzis"
        case sleep = "sen"
        case workout = "trening"
        case trends = "trendy"
        case strap = "opaska"

        /// In Debug `-zakladka opaska` opens a tab directly (screenshots).
        static var atLaunch: Section {
            #if DEBUG
                UserDefaults.standard.string(forKey: "zakladka").flatMap(Section.init) ?? .today
            #else
                .today
            #endif
        }
    }

    /// Nil on sample data.
    var actions: AppActions?
    @State private var section = Section.atLaunch

    var body: some View {
        TabView(selection: $section) {
            Tab(localized(.Common.tabToday), systemImage: "calendar", value: Section.today) {
                TodayScreen(openWorkout: { section = .workout })
            }
            Tab(localized(.Common.tabSleep), systemImage: "bed.double", value: Section.sleep) { SleepScreen() }
            Tab(localized(.Common.tabWorkout), systemImage: "heart", value: Section.workout) { WorkoutScreen() }
            Tab(localized(.Common.tabTrends), systemImage: "chart.xyaxis.line", value: Section.trends) {
                TrendsScreen()
            }
            Tab(localized(.Common.tabStrap), systemImage: "applewatch.side.right", value: Section.strap) {
                StrapScreen(actions: actions)
            }
        }
        .tint(DS.Palette.text.color)
    }
}
