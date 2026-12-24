import HelioAnalytics
import HelioLanguage
import SwiftUI

/// The five zones side by side; the current one is wide and has its name.
struct ZoneStrip: View {
    /// Nil without a current reading: then no zone stands out.
    let current: ZoneRung?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let zones = ZoneRung.allCases.filter { $0.zone != nil }
            let parts: CGFloat = zones.map(weight).reduce(0, +)
            let part = max(0, proxy.size.width - DS.Spacing.xs * CGFloat(zones.count - 1)) / parts
            HStack(spacing: DS.Spacing.xs) {
                ForEach(zones) { zone in
                    segment(zone).frame(width: part * weight(zone))
                }
            }
        }
        .frame(height: DS.Size.touch)
        // The zone is written in full under the strip and in the list.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(reduceMotion ? nil : DS.Motion.change, value: current)
        .accessibilityHidden(true)
    }

    private func segment(_ zone: ZoneRung) -> some View {
        RoundedRectangle(cornerRadius: DS.Radius.zone)
            .fill((zone.tint ?? DS.Palette.line).opacity(zone == current ? 1 : DS.Opacity.context))
            .overlay {
                if zone == current {
                    Text(zone.title)
                        .font(DS.Typography.headline)
                        .foregroundStyle(DS.Palette.background)
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
    }

    private func weight(_ zone: ZoneRung) -> CGFloat { zone == current ? DS.Size.zoneCurrent : 1 }
}

/// Time in every zone, the hardest on top, and below them.
struct ZoneList: View {
    let times: ZoneTimes
    /// Nil after the workout, or without a current reading.
    var current: ZoneRung?

    var body: some View {
        RowsCard {
            ForEach(ZoneRung.allCases.reversed()) { rung in
                let seconds = rung.seconds(in: times)
                SwatchRow(
                    tint: rung.tint, title: rung.title, detail: rung.limits(maximum: times.maximum),
                    value: WorkoutText.clock(seconds), isMissing: seconds == 0, isCurrent: rung == current,
                    isDense: true
                )
                .accessibilityLabel(
                    localized(
                        .Workout.zoneSpoken(
                            title: rung.title, effort: rung.effort,
                            limits: Wording.spoken(rung.limits(maximum: times.maximum))))
                )
                .accessibilityValue(spoken(seconds, isCurrent: rung == current))
            }
        }
    }

    private func spoken(_ seconds: Int, isCurrent: Bool) -> String {
        let time = WorkoutText.spokenClock(seconds)
        return isCurrent ? localized(.Workout.zoneSpokenNow(time: time)) : time
    }
}

extension ZoneRung {
    /// Nil below the zones.
    var tint: ColorToken? { zone == nil ? nil : DS.Palette.zones[rawValue - 1] }
}
