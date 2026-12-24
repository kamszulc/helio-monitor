import HelioLanguage
import SwiftUI

/// What the colours at the top of "Opaska" mean. Every one of them stands next to words.
enum StrapTone {
    case good, busy, attention, low, off

    var tint: ColorToken {
        switch self {
        case .good: DS.Palette.stateGood
        case .busy: DS.Palette.stateBusy
        case .attention: DS.Palette.stateAttention
        case .low: DS.Palette.stateLow
        case .off: DS.Palette.stateOff
        }
    }

    static func connection(isConnected: Bool, isBusy: Bool, hasProblem: Bool) -> StrapTone {
        if isBusy { return .busy }
        if hasProblem { return .attention }
        return isConnected ? .good : .off
    }

    static func battery(_ level: Int?, isCharging: Bool) -> StrapTone {
        guard let level else { return .off }
        if isCharging || level >= 40 { return .good }
        return level >= 20 ? .attention : .low
    }

    static func freshness(lastSync: Date?, now: Date) -> StrapTone {
        guard let lastSync else { return .off }
        return now.timeIntervalSince(lastSync) <= SyncReminder.delay ? .good : .attention
    }
}

/// The strap, its battery and the age of its data in one card, with the button that syncs.
struct StrapHeader: View {
    @Environment(StrapModel.self) private var strap
    @Environment(\.appData) private var data
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var emblem = DS.Size.emblem

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.l) {
            device
            battery
            freshness
            action
        }
        .padding(.vertical, DS.Spacing.s)
    }

    private var now: Date { data?.now ?? .now }

    private var rowLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
    }

    // MARK: - Connection

    private var connection: StrapTone {
        .connection(
            isConnected: strap.isConnected,
            isBusy: strap.isSyncing || strap.isWaitingToSync
                || (!strap.isConnected && strap.problem == nil && strap.activity != nil),
            hasProblem: strap.problem != nil)
    }

    private var device: some View {
        let side = min(emblem, DS.Size.emblemMax)
        return rowLayout {
            Image(systemName: "applewatch.side.right")
                .font(DS.Typography.kindSymbol(side * DS.Size.kindSymbolShare))
                .foregroundStyle(DS.Palette.background)
                .symbolEffect(.breathe, isActive: strap.isSyncing && !reduceMotion)
                .frame(width: side, height: side)
                .background(connection.tint, in: .rect(cornerRadius: DS.Radius.zone))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Helio Strap")
                    .font(DS.Typography.headline)
                    .foregroundStyle(DS.Palette.text)
                Text(strap.connectionTitle)
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Palette.textSecondary)
                    .contentTransition(.opacity)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Battery

    private var battery: some View {
        let level = strap.reading?.batteryLevel
        let isCharging = strap.reading?.isCharging == true
        let tone = StrapTone.battery(level, isCharging: isCharging)
        let value =
            level.map { isCharging ? localized(.Strap.batteryCharging(level: $0)) : "\($0)%" }
            ?? (strap.isAwaitingReading ? localized(.Strap.reading) : localized(.Common.noData))
        return VStack(alignment: .leading, spacing: DS.Spacing.s) {
            rowLayout {
                SymbolTile(symbol: Self.batterySymbol(level, isCharging: isCharging), tint: tone.tint)
                ValueRow(localized(.Strap.battery), value: value)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // No level, no bar: an empty one would read as 0%.
            if let level {
                ProgressView(value: Double(min(max(level, 0), 100)), total: 100)
                    .tint(tone.tint.color)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func batterySymbol(_ level: Int?, isCharging: Bool) -> String {
        if isCharging { return "battery.100percent.bolt" }
        guard let level else { return "battery.0percent" }
        switch level {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    // MARK: - Data

    private var freshness: some View {
        let tone: StrapTone = strap.isSyncing ? .busy : .freshness(lastSync: strap.lastSync, now: now)
        return rowLayout {
            SymbolTile(symbol: Self.freshnessSymbol(tone), tint: tone.tint)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(title)
                    .font(DS.Typography.body)
                    .foregroundStyle(DS.Palette.text)
                Text(note)
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Palette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private static func freshnessSymbol(_ tone: StrapTone) -> String {
        switch tone {
        case .good: "checkmark"
        case .busy: "arrow.triangle.2.circlepath"
        case .attention, .low, .off: "clock"
        }
    }

    private var title: String {
        if strap.isSyncing, let activity = strap.activity { return activity }
        guard let lastSync = strap.lastSync else { return localized(.Strap.syncNever) }
        return localized(.Strap.syncDone(moment: Wording.moment(lastSync, now: now)))
    }

    private var note: String {
        if strap.isSyncing { return localized(.Strap.keepClose) }
        if strap.isOff { return localized(.Strap.syncOffNote) }
        guard StrapTone.freshness(lastSync: strap.lastSync, now: now) == .good else { return SyncReminder.retention }
        return localized(.Strap.syncAutoNote)
    }

    // MARK: - Sync

    @ViewBuilder private var action: some View {
        if strap.isSyncing {
            ProgressView(value: strap.progress)
                .tint(DS.Palette.stateBusy.color)
                .animation(reduceMotion ? nil : DS.Motion.change, value: strap.progress)
                // As high as the button it stands for, so the row does not jump.
                .frame(minHeight: DS.Size.touch)
                .accessibilityLabel(localized(.Strap.syncProgress))
        } else {
            Button {
                Task { await strap.sync() }
            } label: {
                if strap.isWaitingToSync, let activity = strap.activity {
                    BusyLabel(activity)
                } else {
                    Text(localized(strap.problem == nil ? .Strap.syncAction : .Common.actionRetry))
                }
            }
            .buttonStyle(PrimaryButtonStyle(isWide: true))
            .disabled(strap.isWaitingToSync || strap.problem == .wrongKey || !strap.hasKey)
            .accessibilityIdentifier("sync")
        }
    }
}
