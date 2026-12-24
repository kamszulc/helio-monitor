import HelioAnalytics
import HelioLanguage
import SwiftUI

/// Week, month or year, and which one: arrows and, on the first screen of a tab, a swipe go to the one before or after,
/// and the name opens a list of all months and years. Nothing after today and nothing before the first day with data is
/// offered.
struct CalendarPeriodPicker: View {
    @Binding var period: CalendarPeriod
    let today: DayNumber
    /// Nil without any data.
    var earliest: DayNumber?
    /// Off on a pushed screen, where a swipe to the right goes back.
    var swipes = true
    @State private var isChoosing = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: DS.Spacing.s) {
            Picker(localized(.Common.period), selection: unit) {
                ForEach(CalendarPeriod.Unit.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("period-unit")
            HStack(spacing: DS.Spacing.s) {
                arrow(-1, "chevron.left", period.unit.previousTitle)
                if let choice, choice.isWorthwhile {
                    Button {
                        isChoosing = true
                    } label: {
                        // Next to the name, the largest sizes would break it in the middle of a word.
                        let layout =
                            typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: DS.Spacing.xs))
                        layout {
                            title
                            Image(systemName: "chevron.down")
                                .font(DS.Typography.chevron)
                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                .foregroundStyle(DS.Palette.textSecondary)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: DS.Size.touch)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityHint(localized(.Common.periodListHint))
                    .accessibilityIdentifier("period-title")
                    .sheet(isPresented: $isChoosing) { PeriodChooser(period: $period, choice: choice) }
                } else {
                    title.frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("period-title")
                }
                arrow(1, "chevron.right", period.unit.nextTitle)
            }
            // Not on the whole picker: a finger dragged along the segments would change the period as well.
            .periodSwipe($period, today: today, earliest: earliest, isEnabled: swipes)
        }
        #if DEBUG
            // `-ekran wybor` opens the list (screenshots).
            .onAppear {
                if UserDefaults.standard.string(forKey: "ekran") == "wybor" { isChoosing = true }
            }
        #endif
    }

    private var choice: PeriodChoice? { earliest.map { PeriodChoice(earliest: $0, today: today) } }

    private var title: some View {
        Text(PeriodText.title(period, today: today))
            .font(DS.Typography.headline)
            .foregroundStyle(DS.Palette.text)
            .multilineTextAlignment(.center)
            // Larger, "Październik" would not fit between the arrows in one piece.
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : DS.Motion.change, value: period.days)
    }

    private var unit: Binding<CalendarPeriod.Unit> {
        Binding(get: { period.unit }, set: { period = period.changed(to: $0) })
    }

    private func arrow(_ steps: Int, _ symbol: String, _ label: String) -> some View {
        let isAllowed = period.canMove(by: steps, today: today, earliest: earliest)
        return Button {
            period = period.moved(by: steps, today: today)
        } label: {
            Image(systemName: symbol)
                .font(DS.Typography.headline)
                // The circle keeps its size.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(isAllowed ? DS.Palette.text : DS.Palette.textSecondary)
                .opacity(isAllowed ? 1 : DS.Opacity.context)
                .frame(width: DS.Size.touch, height: DS.Size.touch)
                .background(DS.Palette.surface, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle())
        .disabled(!isAllowed)
        .accessibilityLabel(label)
    }
}

extension CalendarPeriod {
    func canMove(by steps: Int, today: DayNumber, earliest: DayNumber?) -> Bool {
        if steps > 0 { return days.upperBound < today }
        guard let earliest else { return false }
        return days.lowerBound > earliest
    }
}

extension View {
    /// A swipe to the right goes to the period before, to the left to the one after.
    func periodSwipe(
        _ period: Binding<CalendarPeriod>, today: DayNumber, earliest: DayNumber?, isEnabled: Bool = true
    ) -> some View {
        contentShape(.rect)
            .simultaneousGesture(
                DragGesture(minimumDistance: DS.Size.touch).onEnded { drag in
                    let (across, down) = (drag.translation.width, drag.translation.height)
                    guard abs(across) > 2 * abs(down) else { return }
                    let steps = across > 0 ? -1 : 1
                    let shown = period.wrappedValue
                    guard shown.canMove(by: steps, today: today, earliest: earliest) else { return }
                    period.wrappedValue = shown.moved(by: steps, today: today)
                }, isEnabled: isEnabled)
    }
}

extension CalendarPeriod.Unit {
    var title: String {
        switch self {
        case .week: localized(.Common.periodWeek)
        case .month: localized(.Common.periodMonth)
        case .year: localized(.Common.periodYear)
        }
    }

    fileprivate var previousTitle: String {
        switch self {
        case .week: localized(.Common.periodPreviousWeek)
        case .month: localized(.Common.periodPreviousMonth)
        case .year: localized(.Common.periodPreviousYear)
        }
    }

    fileprivate var nextTitle: String {
        switch self {
        case .week: localized(.Common.periodNextWeek)
        case .month: localized(.Common.periodNextMonth)
        case .year: localized(.Common.periodNextYear)
        }
    }
}

/// Names of periods and days. A day has no time zone, so all of them are written in GMT.
enum PeriodText {
    /// "15–21 grudnia", "29 grudnia 2025 – 4 stycznia 2026", "Grudzień 2026", "2026". A week of the current year goes
    /// without it.
    static func title(_ period: CalendarPeriod, today: DayNumber) -> String {
        let (first, last) = (period.days.lowerBound, period.days.upperBound)
        switch period.unit {
        case .month: return Wording.capitalized(date(first).formatted(style.month(.wide).year()))
        case .year: return "\(first.year)"
        case .week:
            let days = Date.IntervalFormatStyle(locale: Wording.locale, calendar: style.calendar, timeZone: .gmt)
                .day().month(.wide)
            let isThisYear = first.year == today.year && last.year == today.year
            // The system puts thin spaces around the dash.
            return (date(first)..<date(last)).formatted(isThisYear ? days : days.year())
                .replacing(/[\u{2009}\u{202F}]/, with: " ")
        }
    }

    /// "5 grudnia".
    static func day(_ day: DayNumber) -> String { date(day).formatted(style.day().month(.wide)) }

    /// "5 grudnia 2025".
    static func dayOfYear(_ day: DayNumber) -> String { date(day).formatted(style.day().month(.wide).year()) }

    /// "Grudzień".
    static func month(_ number: Int) -> String { Wording.capitalized(monthName(number, .wide)) }

    /// "gru", "Dec".
    static func shortMonth(_ number: Int) -> String { monthName(number, .abbreviated) }

    /// "w tym tygodniu" or "w wybranym miesiącu".
    static func within(_ period: CalendarPeriod, today: DayNumber) -> String {
        let isCurrent = period.days.contains(today)
        let text: LocalizedStringResource =
            switch period.unit {
            case .week: isCurrent ? .Common.periodWithinCurrentWeek : .Common.periodWithinSelectedWeek
            case .month: isCurrent ? .Common.periodWithinCurrentMonth : .Common.periodWithinSelectedMonth
            case .year: isCurrent ? .Common.periodWithinCurrentYear : .Common.periodWithinSelectedYear
            }
        return localized(text)
    }

    private static var style: Date.FormatStyle { Wording.dateStyle(.gmt) }

    private static func date(_ day: DayNumber) -> Date {
        Date(timeIntervalSince1970: TimeInterval(day.rawValue * 86_400))
    }

    private static func monthName(_ number: Int, _ width: Date.FormatStyle.Symbol.Month) -> String {
        date(DayNumber(year: 2026, month: number, day: 1)).formatted(style.month(width))
    }
}
