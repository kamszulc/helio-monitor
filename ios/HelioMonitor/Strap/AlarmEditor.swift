import HelioLanguage
import HelioProtocol
import SwiftUI

/// The form of a new or an existing alarm. Closes only when the strap has the change.
struct AlarmEditor: View {
    enum Subject: Identifiable, Hashable {
        case new
        case existing(StrapAlarm)

        var id: Self { self }
    }

    @Environment(StrapModel.self) private var strap
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: StrapAlarm
    /// The alarm as the user saw it; nil for a new one.
    private let original: StrapAlarm?

    init(subject: Subject) {
        switch subject {
        case .new:
            original = nil
            _draft = State(initialValue: StrapAlarm(hour: 7, minute: 0))
        case .existing(let alarm):
            original = alarm
            var draft = alarm
            // Who opens an alarm to change it wants it to ring.
            draft.isEnabled = true
            _draft = State(initialValue: draft)
        }
    }

    private var alarms: AlarmModel { strap.alarms }
    private var isSaving: Bool { alarms.saving != nil }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let problem = alarms.problem { AlarmProblemView(problem: problem) }
                    Section {
                        TimeOfDayPicker(localized(.Strap.alarmTime), minute: time)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                    }
                    days
                    if let original { delete(original) }
                }
                .groupedRow()
                .disabled(isSaving)
            }
            .groupedStyle()
            .navigationTitle(original == nil ? localized(.Strap.alarmNew) : localized(.Strap.alarmEdit))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized(.Common.actionCancel), role: .cancel) { dismiss() }.disabled(isSaving)
                }
            }
            .bottomActions {
                Button {
                    apply(original.map { .replace($0, with: draft) } ?? .add(draft))
                } label: {
                    if isSaving { BusyLabel(localized(.Strap.alarmSaving)) } else { Text(localized(.Strap.alarmSave)) }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(isSaving || !strap.isConnected || original == draft)
            }
        }
        .interactiveDismissDisabled(isSaving)
        // A problem of the list does not belong to the form, and the other way round.
        .onAppear { alarms.dismissProblem() }
        // Except when the alarm changed on the strap: then only the list can help.
        .onChange(of: alarms.problem) { _, problem in if problem == .changedOnStrap { dismiss() } }
    }

    private func apply(_ change: AlarmChange) {
        Task { if await alarms.apply(change) { dismiss() } }
    }

    // MARK: - Time

    private var time: Binding<Int> {
        Binding {
            draft.hour * 60 + draft.minute
        } set: { minute in
            draft.setTime(hour: minute / 60, minute: minute % 60)
        }
    }

    // MARK: - Days

    private var days: some View {
        Section {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<7, id: \.self) { day in
                            Toggle(isOn: isOn(day)) {
                                Text(Wording.capitalized(AlarmText.longDays[day]))
                                    .font(DS.Typography.body)
                                    .foregroundStyle(DS.Palette.text)
                            }
                            .tint(DS.Palette.textSecondary.color)
                            .padding(.vertical, DS.Spacing.s)
                        }
                    }
                } else {
                    HStack(spacing: DS.Spacing.xs) {
                        ForEach(0..<7, id: \.self) { day in
                            Toggle(isOn: isOn(day)) { Text(AlarmText.shortDays[day]) }
                                .toggleStyle(DayToggleStyle())
                                .accessibilityLabel(Wording.capitalized(AlarmText.longDays[day]))
                        }
                    }
                }
            }
            .padding(.vertical, DS.Spacing.xs)
        } header: {
            Text(localized(.Strap.alarmRepeat)).footnote().textCase(nil)
        } footer: {
            Text(draft.ringsOnce ? localized(.Strap.alarmOnceNote) : AlarmText.days(draft))
                .footnote()
        }
    }

    private func isOn(_ day: Int) -> Binding<Bool> {
        Binding {
            draft.days.contains(.day(day))
        } set: { isOn in
            draft.days = isOn ? draft.days.union(.day(day)) : draft.days.subtracting(.day(day))
        }
    }

    private func delete(_ alarm: StrapAlarm) -> some View {
        Section {
            Button(role: .destructive) {
                apply(.delete(alarm))
            } label: {
                ValueRow(localized(.Strap.alarmDelete))
            }
            .disabled(!strap.isConnected)
        }
    }
}

/// A round day of the week.
private struct DayToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .font(DS.Typography.cardTitle)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .foregroundStyle(configuration.isOn ? DS.Palette.background : DS.Palette.text)
                .frame(maxWidth: .infinity, minHeight: DS.Size.touch)
                .background(configuration.isOn ? DS.Palette.text : DS.Palette.surfaceRaised, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
