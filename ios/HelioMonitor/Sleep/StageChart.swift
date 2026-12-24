import Charts
import HelioLanguage
import HelioProtocol
import SwiftUI

/// The night as lanes, from waking at the top to deep sleep at the bottom, in the order of the list below it. Stages
/// that follow each other are joined; a break in the data stays empty.
struct StageChart: View {
    let sleep: SleepRecord.MainSleep
    /// Off when the strap does not tell REM apart: an empty lane would look like a night without REM.
    let showsREM: Bool

    var body: some View {
        Chart {
            ForEach(1..<lanes.count, id: \.self) { edge in
                RuleMark(y: .value("lane", Double(edge)))
                    .foregroundStyle(DS.Palette.line)
                    .lineStyle(StrokeStyle(lineWidth: DS.Size.hairline))
            }
            ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                RuleMark(
                    x: .value("time", date(change.time)), yStart: .value("from stage", center(change.from)),
                    yEnd: .value("to stage", center(change.to))
                )
                .foregroundStyle(DS.Palette.stageLink)
                .lineStyle(StrokeStyle(lineWidth: DS.Size.stageLink))
            }
            ForEach(Array(stages.enumerated()), id: \.offset) { _, stage in
                RectangleMark(
                    xStart: .value(localized(.Common.chartMarkFrom), date(stage.start)),
                    xEnd: .value(localized(.Common.chartMarkTo), date(stage.end)),
                    yStart: .value("bottom", center(stage.kind) - DS.Size.stageBlock / 2),
                    yEnd: .value("top", center(stage.kind) + DS.Size.stageBlock / 2)
                )
                .cornerRadius(DS.Radius.mark)
                .foregroundStyle(stage.kind.tint)
            }
        }
        .chartXScale(domain: date(sleep.start)...date(sleep.end))
        .chartYScale(domain: 0...Double(lanes.count))
        .chartYAxis {
            // The lanes have names on the chart, not only colours in the list under it.
            AxisMarks(position: .leading, values: lanes.map(center)) { value in
                AxisValueLabel(anchor: .trailing) {
                    if let height = value.as(Double.self),
                        let kind = lanes.first(where: { abs(center($0) - height) < 0.1 })
                    {
                        Text(kind.title).font(DS.Typography.caption).foregroundStyle(DS.Palette.textSecondary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: times) { value in
                AxisValueLabel(
                    anchor: value.index == 0 ? .topLeading : value.index == value.count - 1 ? .topTrailing : .top
                ) {
                    if let date = value.as(Date.self) {
                        Text(SleepText.time(Int(date.timeIntervalSince1970)))
                            .font(DS.Typography.caption)
                            .foregroundStyle(DS.Palette.textSecondary)
                    }
                }
            }
        }
        .frame(height: DS.Size.stageLane * CGFloat(lanes.count) + DS.Spacing.xl)
        // The same words and times stand below the chart in the user's text size.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            localized(.Sleep.stageChartLabel(times: Wording.spoken(SleepText.times(sleep.start, sleep.end)))))
    }

    var lanes: [SleepStage.Kind] { showsREM ? [.awake, .rem, .light, .deep] : [.awake, .light, .deep] }

    /// Start, end, and the full hour nearest to the middle of a sleep long enough to have room for it.
    private var times: [Date] {
        let middle = (Double(sleep.start + sleep.end) / 2 / 3600).rounded() * 3600
        let hasRoom = sleep.end - sleep.start > 3 * 3600
        return [date(sleep.start)] + (hasRoom ? [Date(timeIntervalSince1970: middle)] : []) + [date(sleep.end)]
    }

    /// Only what lies within the sleep and has a lane.
    var stages: [SleepStage] {
        sleep.stages.filter { lanes.contains($0.kind) }.compactMap { stage in
            let (start, end) = (max(stage.start, sleep.start), min(stage.end, sleep.end))
            return start < end ? SleepStage(kind: stage.kind, start: start, end: end) : nil
        }.sorted { $0.start < $1.start }
    }

    /// Stages that follow each other are joined; the two sides of a gap are not.
    var changes: [(time: Int, from: SleepStage.Kind, to: SleepStage.Kind)] {
        zip(stages, stages.dropFirst()).compactMap { stage, next in
            stage.end == next.start && stage.kind != next.kind ? (next.start, stage.kind, next.kind) : nil
        }
    }

    private func center(_ kind: SleepStage.Kind) -> Double {
        Double(lanes.count - (lanes.firstIndex(of: kind) ?? 0)) - 0.5
    }

    private func date(_ epochSeconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(epochSeconds)) }
}

extension SleepStage.Kind {
    var tint: ColorToken {
        switch self {
        case .awake: DS.Palette.stageAwake
        case .rem: DS.Palette.stageREM
        case .light: DS.Palette.stageLight
        case .deep: DS.Palette.stageDeep
        }
    }
}
