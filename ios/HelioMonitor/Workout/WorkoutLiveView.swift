import HelioAnalytics
import HelioLanguage
import SwiftUI

/// A workout while it lasts.
struct WorkoutLiveView: View {
    let recording: WorkoutRecording
    let maximum: MaximumHeartRate?
    let beatsPerMinute: Int?
    let isConnected: Bool
    /// UTC epoch seconds.
    let time: Int
    @ScaledMetric(relativeTo: .largeTitle) private var timeSize = DS.Size.workoutTime

    var body: some View {
        let input = recording.input(at: time)
        let figures = WorkoutFigures(input, maximum: maximum)
        VStack(alignment: .leading, spacing: DS.Spacing.cards) {
            Text(WorkoutText.clock(figures.activeSeconds))
                .font(DS.Typography.display(timeSize, limit: DS.Size.workoutTimeMax, weight: .semibold))
                .foregroundStyle(DS.Palette.workout)
                .lineLimit(1)
                .minimumScaleFactor(DS.Size.workoutTimeScale)
                .padding(.horizontal, DS.Spacing.s)
                .accessibilityLabel(
                    localized(.Workout.liveTimeSpoken(time: WorkoutText.spokenClock(figures.activeSeconds))))
            PulseHeader(
                beatsPerMinute: beatsPerMinute, maximum: maximum, note: note, isWorkout: true,
                isPaused: recording.pausedSince != nil, isWaiting: isWaiting)
            WorkoutZones(zones: figures.zones, current: current)
            HeartRateSummary(
                figures: figures, trace: recording.heartRate.isEmpty ? [] : WorkoutTrace.points(input),
                isWaiting: isWaiting)
            if let gaps = WorkoutText.gaps(figures) {
                RowsCard { ValueRow(localized(.Workout.factGaps), value: gaps).padding(.vertical, DS.Spacing.m) }
            }
        }
    }

    /// During a pause no zone is counted, so none is marked.
    private var current: ZoneRung? {
        guard let beatsPerMinute, let maximum, recording.pausedSince == nil else { return nil }
        return ZoneRung(heartRate: beatsPerMinute, maximum: maximum)
    }

    /// Connected, and the first number has not arrived.
    private var isWaiting: Bool { isConnected && beatsPerMinute == nil && recording.pausedSince == nil }

    var note: String? {
        if let since = recording.pausedSince {
            return localized(.Workout.livePausedNote(time: WorkoutText.clock(max(0, time - since))))
        }
        if beatsPerMinute != nil { return nil }
        return isConnected
            ? localized(.Workout.liveWaitingNote)
            : localized(.Workout.liveLostNote)
    }
}

/// Average and highest heart rate so far, next to its line.
private struct HeartRateSummary: View {
    let figures: WorkoutFigures
    let trace: [TrendPoint]
    let isWaiting: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.l) {
                numbers.fixedSize()
                Spacer(minLength: 0)
                chart.frame(width: DS.Size.traceWidth)
            }
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                numbers
                chart
            }
        }
        .cardSurface()
    }

    private var numbers: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            number(
                localized(.Workout.numberAverage), figures.averageHeartRate,
                spoken: { localized(.Workout.numberAverageSpoken(rate: $0)) })
            number(
                localized(.Workout.numberHighest), figures.highestHeartRate,
                spoken: { localized(.Workout.numberHighestSpoken(rate: $0)) })
        }
    }

    private func number(_ title: String, _ value: Double?, spoken: (String) -> String) -> some View {
        let reading = WorkoutText.heartRate(value)
        return HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
            Text(title).font(DS.Typography.label).foregroundStyle(DS.Palette.textSecondary)
            if reading == nil, isWaiting {
                LoadingText(title: localized(.Common.waiting), spoken: localized(.Common.waitingReading))
            } else {
                Text(reading?.parts.first?.number ?? localized(.Common.noData))
                    .font(DS.Typography.headline.monospacedDigit())
                    .foregroundStyle(reading == nil ? DS.Palette.textSecondary : DS.Palette.text)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            spoken(
                reading?.spoken
                    ?? (isWaiting ? localized(.Common.waitingReadingInline) : localized(.Common.noDataInline))))
    }

    @ViewBuilder private var chart: some View {
        if trace.contains(where: { $0.value != nil }) {
            TrendChart(measure: .liveHeartRate, points: trace, compact: true)
        }
    }
}

/// Time, average and highest heart rate of a saved workout.
struct WorkoutNumbers: View {
    let figures: WorkoutFigures
    /// The strap's own numbers, for its workouts.
    var average: Double?
    var highest: Double?
    @Environment(StrapModel.self) private var strap: StrapModel?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: DS.Spacing.xl) { numbers }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: DS.Spacing.m) { numbers }
        }
        .cardSurface()
    }

    @ViewBuilder private var numbers: some View {
        number(localized(.Workout.numberTime), WorkoutText.time(figures.activeSeconds), tint: DS.Palette.workout)
        number(localized(.Workout.numberAverageHeartRate), WorkoutText.heartRate(average ?? figures.averageHeartRate))
        number(localized(.Workout.numberHighest), WorkoutText.heartRate(highest ?? figures.highestHeartRate))
    }

    private func number(_ title: String, _ reading: MeasureReading?, tint: ColorToken = DS.Palette.text) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(title).font(DS.Typography.label).foregroundStyle(DS.Palette.textSecondary)
            if let part = reading?.parts.first {
                Text(part.number).font(DS.Typography.value).foregroundStyle(tint)
            } else {
                MeasureValue(reading: nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(reading?.spoken ?? strap.missing(localized(.Common.noDataInline)))")
    }
}

/// Time in zones, or what is needed to work them out.
struct WorkoutZones: View {
    let zones: ZoneTimes?
    var current: ZoneRung?

    var body: some View {
        if let zones {
            ZoneList(times: zones, current: current)
            CardNote(localized(.Workout.zoneMaximumNote(rate: zones.maximum.value)))
        } else {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                Text(localized(.Workout.zoneMissing)).lead()
                NavigationLink(localized(.Workout.zoneProfile), value: WorkoutScreen.Destination.profile)
                    .buttonStyle(SecondaryButtonStyle())
            }
            .cardSurface()
        }
    }
}

/// Heart rate from start to end; the line breaks where nothing was measured.
struct WorkoutTrace: View {
    let points: [TrendPoint]

    var body: some View {
        CardGroup(title: localized(.Workout.traceTitle)) {
            // VoiceOver reads the title of the chart; this one is not live.
            TrendChart(
                title: localized(.Workout.traceTitle), tint: Measure.liveHeartRate.tint,
                symbol: Measure.liveHeartRate.symbol,
                points: points, isCard: true, scale: .plain(unit: Measure.liveHeartRate.unit))
        }
    }

    nonisolated private static let mostPoints = 240

    /// Averages of equal stretches of time. One without a reading, also a pause, is a gap.
    /// - Parameter step: Seconds of a stretch. Nil: as short as the readings of the strap allow.
    nonisolated static func points(_ workout: WorkoutInput, step: Int? = nil) -> [TrendPoint] {
        let length = workout.end - workout.start
        guard length > 0 else { return [] }
        let step = step ?? max(ZoneTimes.longestGap, (length + mostPoints - 1) / mostPoints)
        var sums = Array(repeating: (sum: 0.0, count: 0), count: (length + step - 1) / step)
        for sample in workout.heartRate where sample.time >= workout.start && sample.time < workout.end {
            let index = (sample.time - workout.start) / step
            sums[index].sum += sample.value
            sums[index].count += 1
        }
        return sums.enumerated().map { index, part in
            TrendPoint(
                date: Date(timeIntervalSince1970: TimeInterval(workout.start + index * step)),
                value: part.count == 0 ? nil : part.sum / Double(part.count))
        }
    }
}
