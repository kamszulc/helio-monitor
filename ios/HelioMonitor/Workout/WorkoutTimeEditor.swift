import HelioLanguage
import SwiftUI

/// Cuts a workout to the part that was one, for example when nobody ended the recording.
struct WorkoutTimeEditor: View {
    let recorded: Range<Int>
    /// Returns false when it could not be saved. Nil: all of the recording.
    let save: (Range<Int>?) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var start: Date
    @State private var end: Date
    @State private var isSaving = false
    @State private var hasFailed = false

    /// The shortest part that can be kept.
    nonisolated static let shortest = 60

    init(recorded: Range<Int>, chosen: Range<Int>, save: @escaping (Range<Int>?) async -> Bool) {
        self.recorded = recorded
        self.save = save
        _start = State(initialValue: Self.date(chosen.lowerBound))
        _end = State(initialValue: Self.date(chosen.upperBound))
    }

    private static func date(_ time: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(time)) }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        DatePicker(
                            localized(.Workout.timeStart), selection: $start,
                            in: Self.date(recorded.lowerBound)...Self.date(recorded.upperBound - Self.shortest),
                            displayedComponents: components)
                        DatePicker(
                            localized(.Workout.timeEnd), selection: $end,
                            in: Self.date(recorded.lowerBound + Self.shortest)...Self.date(recorded.upperBound),
                            displayedComponents: components)
                    } footer: {
                        VStack(alignment: .leading, spacing: DS.Spacing.s) {
                            Text(footer).footnote()
                            if hasFailed {
                                Text(localized(.Workout.timeFailed)).footnote()
                            }
                        }
                    }
                    if chosen != recorded {
                        Section {
                            Button(localized(.Workout.timeRestore)) {
                                start = Self.date(recorded.lowerBound)
                                end = Self.date(recorded.upperBound)
                            }
                            .foregroundStyle(DS.Palette.text)
                        }
                    }
                }
                .font(DS.Typography.body)
                .foregroundStyle(DS.Palette.text)
                .environment(\.locale, Wording.locale)
                .groupedRow()
                .disabled(isSaving)
            }
            .groupedStyle()
            .navigationTitle(localized(.Workout.interval))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized(.Common.actionCancel), role: .cancel) { dismiss() }.disabled(isSaving)
                }
            }
            .bottomActions {
                Button(localized(.Workout.timeSave)) { Task { await apply() } }
                    .buttonStyle(PrimaryButtonStyle(isWide: true))
                    .disabled(isSaving || chosen == nil)
            }
        }
        .interactiveDismissDisabled(isSaving)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    private var footer: String {
        guard chosen != nil else { return localized(.Workout.timeInvalid) }
        return localized(.Workout.timeNote(interval: WorkoutText.interval(recorded)))
    }

    /// The day matters only for a recording over midnight.
    private var components: DatePickerComponents {
        Calendar.current.isDate(Self.date(recorded.lowerBound), inSameDayAs: Self.date(recorded.upperBound))
            ? .hourAndMinute : [.date, .hourAndMinute]
    }

    private var chosen: Range<Int>? { Self.range(from: start, to: end, in: recorded) }

    /// What the pickers say, within the recording. They count in minutes, so a whole recording may lose the seconds
    /// at its ends: those are taken back.
    nonisolated static func range(from start: Date, to end: Date, in recorded: Range<Int>) -> Range<Int>? {
        var lower = max(recorded.lowerBound, Int(start.timeIntervalSince1970))
        var upper = min(recorded.upperBound, Int(end.timeIntervalSince1970))
        if lower - recorded.lowerBound < 60 { lower = recorded.lowerBound }
        if recorded.upperBound - upper < 60 { upper = recorded.upperBound }
        return upper - lower >= shortest ? lower..<upper : nil
    }

    private func apply() async {
        guard let chosen else { return }
        isSaving = true
        hasFailed = !(await save(chosen == recorded ? nil : chosen))
        isSaving = false
        if !hasFailed { dismiss() }
    }
}
