import HelioAnalytics
import HelioLanguage
import SwiftUI

/// The live heart rate, large enough to read at arm's length, with its zone as a colour and in words.
struct PulseHeader: View {
    let beatsPerMinute: Int?
    let maximum: MaximumHeartRate?
    /// Why there is no number, or what is worth knowing about it.
    let note: String?
    /// During a workout the number is as large as it gets, and a pause marks no zone.
    var isWorkout = false
    var isPaused = false
    /// The first number is still to come.
    var isWaiting = false
    @ScaledMetric(relativeTo: .largeTitle) private var size = DS.Size.heroNumber
    @ScaledMetric(relativeTo: .largeTitle) private var workoutSize = DS.Size.pulseNumber
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Group {
                if let beatsPerMinute {
                    ViewThatFits(in: .horizontal) {
                        HStack(
                            alignment: isWorkout ? .center : .lastTextBaseline,
                            spacing: isWorkout ? DS.Spacing.m : DS.Spacing.xs
                        ) {
                            number(beatsPerMinute)
                        }
                        VStack(alignment: .leading, spacing: 0) { number(beatsPerMinute) }
                    }
                } else if isWaiting {
                    LoadingText(
                        title: localized(.Common.waiting), spoken: localized(.Common.waitingReading),
                        font: DS.Typography.title)
                } else {
                    Text(localized(.Common.noData))
                        .font(DS.Typography.title)
                        .foregroundStyle(DS.Palette.textSecondary)
                }
            }
            .padding(.horizontal, isWorkout ? DS.Spacing.s : 0)
            if maximum != nil { ZoneStrip(current: isPaused ? nil : rung) }
            Group {
                if let rung, let maximum, !isPaused {
                    Text(rung.summary(maximum: maximum))
                        .font(DS.Typography.label)
                        .foregroundStyle(DS.Palette.textSecondary)
                        .multilineTextAlignment(isWorkout ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: isWorkout ? .center : .leading)
                }
                if let note { Text(note).lead() }
            }
            .padding(.horizontal, isWorkout ? DS.Spacing.s : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder private func number(_ value: Int) -> some View {
        Text("\(value)")
            .font(
                isWorkout
                    ? DS.Typography.display(workoutSize, limit: DS.Size.pulseNumberMax)
                    : DS.Typography.display(size, limit: DS.Size.heroNumberMax)
            )
            .foregroundStyle(DS.Palette.text)
            .lineLimit(1)
            .fixedSize()
            // Digits have a lot of empty line above and below them at this size.
            .padding(.vertical, isWorkout ? -DS.Spacing.l : -DS.Spacing.xs)
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : DS.Motion.change, value: value)
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            if isWorkout {
                Image(systemName: Measure.restingHeartRate.symbol)
                    .font(DS.Typography.title)
                    .foregroundStyle(DS.Palette.heartRate)
            }
            Text(Measure.liveHeartRate.unit)
                .font(DS.Typography.unit)
                .foregroundStyle(DS.Palette.textSecondary)
        }
    }

    private var rung: ZoneRung? {
        guard let beatsPerMinute, let maximum else { return nil }
        return ZoneRung(heartRate: beatsPerMinute, maximum: maximum)
    }

    private var spoken: String {
        let reading = WorkoutText.heartRate(beatsPerMinute.map(Double.init))
        return [
            Measure.liveHeartRate.accessibilityText(
                for: reading,
                missing: isWaiting ? localized(.Common.waitingReadingInline) : localized(.Common.noDataInline)),
            rung.map { "\($0.title), \($0.effort)" }, note,
        ].compactMap(\.self).joined(separator: ". ")
    }
}
