import HelioLanguage
import HelioProtocol
import SwiftUI

/// The night itself: how long, against the usual length, and when which stage was.
struct NightCard: View {
    let night: SleepNight
    @Environment(StrapModel.self) private var strap: StrapModel?
    @ScaledMetric(relativeTo: .largeTitle) private var size = DS.Size.nightNumber

    var body: some View {
        let reading = night.stages.map { Measure.sleep.reading(Double($0.asleep), norm: night.usualSleep) }
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            SymbolLabel(
                title: SleepText.night(night.day, today: night.today), symbol: Measure.sleep.symbol,
                tint: Measure.sleep.tint
            )
            .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.m) {
                    length(reading).fixedSize()
                    Spacer(minLength: 0)
                    status(reading)
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    length(reading)
                    status(reading)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(localized(.Sleep.cardLengthSpoken(value: spoken(reading))))
            if let sleep = night.sleep, !sleep.stages.isEmpty {
                StageChart(sleep: sleep, showsREM: sleep.remMinutes != nil || sleep.stages.contains { $0.kind == .rem })
                    .id(night.day)
            }
        }
        .cardSurface()
    }

    private func length(_ reading: MeasureReading?) -> some View {
        MeasureValue(
            reading: reading, font: DS.Typography.display(size, limit: DS.Size.nightNumberMax),
            unitFont: DS.Typography.value, unitTint: DS.Palette.text)
    }

    @ViewBuilder private func status(_ reading: MeasureReading?) -> some View {
        if let status = reading?.norm?.status.label {
            Text(Wording.capitalized(status))
                .font(DS.Typography.label)
                .foregroundStyle(DS.Palette.textSecondary)
        }
    }

    private func spoken(_ reading: MeasureReading?) -> String {
        guard let reading else { return strap.missing(localized(.Common.noDataInline)) }
        return [reading.spoken, reading.footnote].compactMap(\.self).joined(separator: ", ")
    }
}

/// Time and share of every stage. The colours are those of the chart, and so is the order.
struct StageCard: View {
    let night: SleepNight
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        if let stages = night.stages, !stages.parts.isEmpty {
            RowsCard {
                if let awake = stages.awake { row(.awake, awake, stages) }
                ForEach(stages.parts, id: \.kind) { row($0.kind, $0.minutes, stages) }
                if stages.withoutStage > 0 {
                    row(nil, localized(.Sleep.stageNone), stages.withoutStage, share: stages.share(stages.withoutStage))
                }
                if stages.unrecorded > 0 { row(nil, localized(.Sleep.stageGap), stages.unrecorded, share: nil) }
            }
            if let note = night.stagesNote { CardNote(note) }
        } else {
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                Text(
                    night.isImported
                        ? localized(.Sleep.stagesMissingZepp) : localized(.Sleep.stagesMissingStrap)
                )
                .lead()
                if let awake = night.stages?.awake {
                    ValueRow(localized(.Sleep.stageAwake), value: SleepText.shortDuration(awake))
                }
            }
            .cardSurface()
        }
    }

    private func row(_ kind: SleepStage.Kind, _ minutes: Int?, _ stages: StageBreakdown) -> some View {
        row(kind.tint, kind.title, minutes, share: minutes.flatMap(stages.share))
    }

    private func row(_ tint: ColorToken?, _ title: String, _ minutes: Int?, share: Int?) -> some View {
        SwatchRow(
            tint: tint, title: title, detail: share.map { "\($0)%" },
            value: minutes.map(SleepText.shortDuration) ?? strap.missing(), isMissing: minutes == nil,
            alignsDetailWithValue: true)
    }
}

/// What the body did, the strap's rating, debt and naps.
struct SleepNightView: View {
    let night: SleepNight
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            if let sleep = night.sleep {
                RowsCard {
                    row(localized(.Sleep.rowTimes), SleepText.times(sleep.start, sleep.end))
                    if night.isImported {
                        row(localized(.Sleep.rowSource), "Zepp")
                    } else {
                        row(localized(.Sleep.rowStrapScore), night.strapScore.map(Wording.percent) ?? strap.missing())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(
                                Wording.spoken(
                                    localized(
                                        .Sleep.rowStrapScoreSpoken(
                                            value: night.strapScore.map(Wording.percent) ?? strap.missing()))))
                    }
                }
                vitals
            }
            CardGroup(title: localized(.Sleep.debtTitle), note: night.debtNote) {
                RowsCard {
                    row(
                        localized(.Sleep.debtRow),
                        night.debtMinutes == nil ? strap.missing(night.debtText) : night.debtText)
                }
            }
            naps
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var vitals: some View {
        CardGroup(title: localized(.Sleep.vitalsTitle), note: night.vitals?.note) {
            if let vitals = night.vitals {
                RowsCard {
                    ForEach(NightVitals.measures) { measure in
                        NavigationLink(value: SleepScreen.Destination.measure(measure, night.day)) {
                            MeasureRow(measure: measure, reading: vitals.reading(measure))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            } else {
                Text(localized(.Sleep.vitalsPending)).lead().cardSurface()
            }
        }
    }

    private var naps: some View {
        CardGroup(title: localized(.Sleep.napsTitle)) {
            if let naps = night.record?.naps, !naps.isEmpty {
                RowsCard {
                    ForEach(naps, id: \.start) { nap in
                        row(SleepText.times(nap.start, nap.end), SleepText.shortDuration(nap.minutesAsleep))
                    }
                }
            } else {
                Text(
                    night.record == nil
                        ? strap.missing(localized(.Sleep.napsNoData))
                        : night.isImported
                            ? localized(.Sleep.napsZepp)
                            : localized(.Sleep.napsStrap)
                )
                .lead()
                .cardSurface()
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        ValueRow(title, value: value).padding(.vertical, DS.Spacing.m)
    }
}
