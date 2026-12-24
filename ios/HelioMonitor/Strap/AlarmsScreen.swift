import HelioLanguage
import HelioProtocol
import SwiftUI

/// The alarms kept on the strap. Without a connection it shows the last known list and says so.
struct AlarmsScreen: View {
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editor: AlarmEditor.Subject?

    private var alarms: AlarmModel { strap.alarms }
    private var canChange: Bool { strap.isConnected && alarms.known != nil && alarms.saving == nil }

    var body: some View {
        List {
            Group {
                if !strap.isConnected { away }
                if let problem = alarms.problem, editor == nil { AlarmProblemView(problem: problem) { retry() } }
                if let known = alarms.known {
                    list(known)
                } else if strap.isConnected, alarms.problem == nil {
                    BusyLabel(localized(.Strap.alarmsReading))
                        .font(DS.Typography.body)
                        .foregroundStyle(DS.Palette.textSecondary)
                }
            }
            .groupedRow()
        }
        .groupedStyle()
        .animation(reduceMotion ? nil : DS.Motion.change, value: alarms.known?.list)
        .animation(reduceMotion ? nil : DS.Motion.change, value: alarms.problem)
        .animation(reduceMotion ? nil : DS.Motion.change, value: strap.isConnected)
        .navigationTitle(localized(.Strap.alarms))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(localized(.Strap.alarmAdd), systemImage: "plus") { editor = .new }
                .disabled(!canChange || alarms.known?.list.isFull != false)
        }
        .sheet(item: $editor) { AlarmEditor(subject: $0) }
        .task(id: strap.isConnected) { await alarms.follow() }
        #if DEBUG
            // `-alarm nowy` opens the form (screenshots).
            .onChange(of: strap.isConnected && alarms.known != nil, initial: true) { _, isReady in
                if isReady, UserDefaults.standard.string(forKey: "alarm") == "nowy" { editor = .new }
            }
        #endif
    }

    private func retry() { Task { await alarms.refresh() } }

    // MARK: - Without the strap

    private var away: some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Label {
                        Text(localized(strap.isOff ? .Strap.alarmsOff : .Strap.alarmsNoConnection))
                    } icon: {
                        Image(systemName: "antenna.radiowaves.left.and.right.slash")
                            .foregroundStyle(DS.Palette.stateAttention)
                    }
                    .font(DS.Typography.headline)
                    .foregroundStyle(DS.Palette.text)
                    Text(
                        alarms.known == nil
                            ? localized(.Strap.alarmsOnStrap)
                            : localized(.Strap.alarmsLastKnown)
                    )
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Palette.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                Button {
                    Task { await strap.sync() }
                } label: {
                    if strap.isWaitingToSync, let activity = strap.activity {
                        BusyLabel(activity)
                    } else {
                        Text(localized(.Strap.alarmsConnect))
                    }
                }
                .buttonStyle(PrimaryButtonStyle(isWide: true))
                .disabled(strap.isWaitingToSync || strap.problem == .wrongKey || !strap.hasKey)
            }
            .padding(.vertical, DS.Spacing.s)
        }
    }

    // MARK: - List

    @ViewBuilder private func list(_ known: AlarmModel.Known) -> some View {
        let sorted = known.list.alarms.sorted { ($0.hour, $0.minute, $0.id) < ($1.hour, $1.minute, $1.id) }
        Section {
            if sorted.isEmpty {
                EmptyState(
                    title: localized(.Strap.alarmsEmptyTitle),
                    message: localized(.Strap.alarmsEmptyMessage), symbol: "alarm",
                    actionTitle: canChange && !known.list.isFull ? localized(.Strap.alarmAdd) : nil,
                    action: { editor = .new },
                    tint: DS.Palette.groupAlarms
                )
                .listRowInsets(EdgeInsets())
            }
            ForEach(sorted) { alarm in
                AlarmRow(alarm: alarm, saving: alarms.saving, edit: { editor = .existing(alarm) }) { isEnabled in
                    var changed = alarm
                    changed.isEnabled = isEnabled
                    Task { await alarms.apply(.replace(alarm, with: changed)) }
                }
                .disabled(!canChange)
                .swipeActions(allowsFullSwipe: false) {
                    if canChange {
                        Button(localized(.Strap.delete), role: .destructive) {
                            Task { await alarms.apply(.delete(alarm)) }
                        }
                    }
                }
            }
        } footer: {
            Text(footer(known)).footnote()
        }
    }

    private func footer(_ known: AlarmModel.Known) -> String {
        let read = localized(.Strap.alarmsRead(moment: Wording.moment(known.date, now: data?.now ?? .now)))
        let limit = known.list.limit
        let room = localized(
            known.list.isFull ? .Strap.alarmsCapacityFull(count: limit) : .Strap.alarmsCapacity(count: limit))
        return localized(.Strap.alarmsClock(read: read, room: room))
    }
}

/// Time and days, which open the form, and a switch.
private struct AlarmRow: View {
    let alarm: StrapAlarm
    let saving: AlarmChange?
    let edit: () -> Void
    let setEnabled: (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    /// What was asked for while the strap is saving it, with a note that it is not there yet.
    private var wanted: StrapAlarm? {
        switch saving {
        case .replace(alarm, let new)?: new
        case .delete(alarm)?: alarm
        default: nil
        }
    }

    var body: some View {
        let shown = wanted ?? alarm
        HStack(spacing: DS.Spacing.m) {
            // At the largest sizes the time needs the whole width.
            if !typeSize.isAccessibilitySize {
                SymbolTile(symbol: "alarm.fill", tint: shown.isEnabled ? DS.Palette.groupAlarms : DS.Palette.stateOff)
            }
            Button(action: edit) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text(AlarmText.time(shown))
                        .font(DS.Typography.valueLarge)
                        .foregroundStyle(shown.isEnabled ? DS.Palette.text : DS.Palette.textSecondary)
                        .contentTransition(.numericText())
                    if wanted == nil {
                        Text(AlarmText.days(shown))
                            .font(DS.Typography.label)
                            .foregroundStyle(DS.Palette.textSecondary)
                    } else {
                        BusyLabel(localized(.Strap.alarmSaving))
                            .font(DS.Typography.label)
                            .foregroundStyle(DS.Palette.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(AlarmText.spoken(shown))
            .accessibilityHint(localized(.Strap.alarmHint))
            Toggle(
                isOn: Binding {
                    shown.isEnabled
                } set: {
                    setEnabled($0)
                }
            ) { EmptyView() }
            .labelsHidden()
            .tint(DS.Palette.groupAlarms.color)
            .accessibilityLabel(localized(.Strap.alarmSpoken(alarm: AlarmText.spoken(shown))))
        }
        .padding(.vertical, DS.Spacing.xs)
    }
}

/// What went wrong with the alarms, on the list or in the form.
struct AlarmProblemView: View {
    let problem: AlarmProblem
    var retry: (() -> Void)?

    var body: some View {
        EmptyState(
            title: problem.title, message: problem.advice, symbol: "exclamationmark.triangle",
            actionTitle: problem == .notRead && retry != nil ? localized(.Common.actionRetry) : nil,
            action: { retry?() },
            tint: DS.Palette.stateAttention
        )
        .listRowInsets(EdgeInsets())
        .onChange(of: problem, initial: true) {
            AccessibilityNotification.Announcement("\(problem.title). \(problem.advice)").post()
        }
    }
}
