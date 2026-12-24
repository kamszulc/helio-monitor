import HelioAnalytics
import HelioLanguage
import HelioProtocol
import HelioSync
import SwiftUI

/// A calendar with every day the phone may have a night of, for going far back at once.
struct NightChooser: View {
    let days: ClosedRange<CalendarDay>
    let choose: (CalendarDay) -> Void
    @State private var date: Date
    @Environment(\.dismiss) private var dismiss

    private static let clock = DayClock()

    init(day: CalendarDay, days: ClosedRange<CalendarDay>, choose: @escaping (CalendarDay) -> Void) {
        self.days = days
        self.choose = choose
        _date = State(initialValue: Self.clock.noon(of: DayNumber(day)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker(localized(.Sleep.chooserDay), selection: $date, in: range, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(DS.Palette.sleep.color)
                    .environment(\.locale, Wording.locale)
                    // A calendar has seven columns whatever the size.
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(.horizontal, DS.Spacing.screen)
            }
            .background(DS.Palette.background)
            .navigationTitle(localized(.Sleep.chooserDay))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(localized(.Common.actionCancel)) { dismiss() } }
            }
            .bottomActions {
                Button(localized(.Sleep.chooserShow)) {
                    let day = CalendarDay(Self.clock.day(of: date))
                    choose(min(max(day, days.lowerBound), days.upperBound))
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .accessibilityIdentifier("show-night")
            }
        }
        .presentationDetents([.large])
    }

    private var range: ClosedRange<Date> {
        Self.clock.start(of: DayNumber(days.lowerBound))...Self.clock.noon(of: DayNumber(days.upperBound))
    }
}
