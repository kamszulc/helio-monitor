import Foundation
import HelioProtocol

/// What saved history looks like: counts, ages and formats, never measurements.
struct TypeReport: Equatable {
    let type: HistoryType
    var chunks = 0
    var bytes = 0
    var records = 0
    var withValue = 0
    var skipped = 0
    var droppedBytes = 0
    var oldest: Int?
    var newest: Int?
    /// Of the payload as the strap sends it, for telling formats apart.
    var recordSizes: Set<Int> = []
    var problems: [String: Int] = [:]

    init(type: HistoryType, entries: [DumpFolder.Entry], timeZone: TimeZone = .current) {
        self.type = type
        for entry in entries {
            let parsed = ParsedChunk(entry.chunk, timeZone: timeZone, now: entry.fetched)
            chunks += 1
            bytes += entry.chunk.payload.count
            records += parsed.recordTimes.count
            withValue += parsed.withValue
            skipped += parsed.skipped
            droppedBytes += parsed.droppedBytes
            oldest = (parsed.recordTimes + [oldest].compactMap(\.self)).min()
            newest = (parsed.recordTimes + [newest].compactMap(\.self)).max()
            if let size = entry.chunk.recordSize { recordSizes.insert(size) }
            if let problem = parsed.problem { problems[problem, default: 0] += 1 }
        }
    }

    func line(now: Date) -> String {
        func age(_ time: Int?) -> String {
            time.map { String(format: "%.1f d", (now.timeIntervalSince1970 - Double($0)) / 86_400) } ?? "-"
        }
        var line = "\(type.rawValue) \(type.name): \(chunks) chunks, \(bytes) bytes, "
        line += "\(records) records, \(withValue) with a value"
        line += ", oldest \(age(oldest)), newest \(age(newest)), skipped \(skipped), dropped bytes \(droppedBytes)"
        if !recordSizes.isEmpty { line += ", record size \(recordSizes.sorted())" }
        for (problem, count) in problems.sorted(by: { $0.key < $1.key }) { line += ", UNREADABLE \(count)x \(problem)" }
        return line
    }
}

/// Answers the open question about stress 0: is it a result or a gap?
struct StressZeros: Equatable {
    var minutes = 0
    var zeros = 0
    /// Zeros in minutes in which the strap was not worn or was charging, or unknown.
    var zerosNotWorn = 0
    var gaps = 0
    /// Neither 0 to 100 nor 0xFF.
    var other = 0

    init(stress: [HistoryChunk], activity: [HistoryChunk], now: Date) {
        var worn: [Int: Bool] = [:]
        for chunk in activity {
            guard case .activity(let records) = HealthParser.parse(chunk, now: now).records else { continue }
            for record in records { worn[record.time] = record.isWorn }
        }
        for chunk in stress {
            for (index, value) in chunk.payload.enumerated() {
                minutes += 1
                switch value {
                case 0:
                    zeros += 1
                    if worn[chunk.firstRecordTime.epochSeconds + index * 60] != true { zerosNotWorn += 1 }
                case 1...100: break
                case 0xFF: gaps += 1
                default: other += 1
                }
            }
        }
    }

    var line: String {
        "stress per minute: \(minutes) minutes, \(zeros) zeros (\(zerosNotWorn) of them not worn or unknown), "
            + "\(gaps) gaps, \(other) other"
    }
}

/// Two fetches of the same period, chunk by chunk.
struct Comparison: Equatable {
    var same = 0
    /// Longer than before: the strap added records at the end.
    var extended = 0
    /// Bytes that were 0xFF before and have a value now.
    var filledBytes = 0
    /// Bytes that had a value and have another one now.
    var changedBytes = 0
    /// Shorter than before, or not offered from the same time.
    var missing = 0

    init(old: [HistoryChunk], new: [HistoryChunk]) {
        let byTime = Dictionary(new.map { ($0.firstRecordTime.epochSeconds, $0.payload) }) { first, _ in first }
        for chunk in old {
            guard let payload = byTime[chunk.firstRecordTime.epochSeconds], payload.count >= chunk.payload.count
            else {
                missing += 1
                continue
            }
            let differences = zip(chunk.payload, payload).filter { $0 != $1 }
            filledBytes += differences.count { $0.0 == 0xFF }
            changedBytes += differences.count { $0.0 != 0xFF }
            if payload.count > chunk.payload.count { extended += 1 } else if differences.isEmpty { same += 1 }
        }
    }

    var line: String {
        "\(same) the same, \(extended) longer, \(missing) missing, "
            + "\(filledBytes) empty bytes filled in, \(changedBytes) bytes changed"
    }
}

/// Whether the nights read from the strap make sense, without saying anything about them.
struct SleepCheck: Equatable {
    var nights = 0
    var naps = 0
    /// Shorter than 1 h or longer than 16 h.
    var oddLength = 0
    var withoutStages = 0
    /// Stages overlap or reach outside the night.
    var badStages = 0
    /// The stages add up to something else than the strap's own totals, by more than 5 minutes.
    var otherTotals = 0
    var withScore = 0

    init(_ records: [SleepRecord]) {
        naps = records.reduce(0) { $0 + $1.naps.count }
        for night in records.compactMap(\.mainSleep) {
            nights += 1
            if !(3600...16 * 3600).contains(night.end - night.start) { oddLength += 1 }
            if night.score != nil { withScore += 1 }
            guard !night.stages.isEmpty else {
                withoutStages += 1
                continue
            }
            let overlaps = zip(night.stages, night.stages.dropFirst()).contains { $1.start < $0.end }
            if overlaps || night.stages.contains(where: { $0.start < night.start || $0.end > night.end }) {
                badStages += 1
            }
            let totals: [(SleepStage.Kind, Int?)] = [
                (.rem, night.remMinutes), (.light, night.lightMinutes), (.deep, night.deepMinutes),
                (.awake, night.awakeMinutes),
            ]
            let differs = totals.contains { kind, total in
                guard let total else { return false }
                let sum = night.stages.filter { $0.kind == kind }.reduce(0) { $0 + $1.end - $1.start } / 60
                return abs(sum - total) > 5
            }
            if differs { otherTotals += 1 }
        }
    }

    var line: String {
        "sleep: \(nights) nights, \(naps) naps, \(oddLength) of an odd length, \(withoutStages) without stages, "
            + "\(badStages) with impossible stages, \(otherTotals) with other totals, \(withScore) with a score"
    }
}

/// Whether each workout's detail, fetched with the cursor of its summary, belongs to it.
struct WorkoutCheck: Equatable {
    var workouts = 0
    var withDetail = 0
    /// Of those with a detail: enough readings for its length, at least one in 5 seconds.
    var dense = 0
    var withAverage = 0

    init(summaries: [HistoryChunk], details: [HistoryChunk]) {
        let times = details.compactMap { try? WorkoutDetail($0) }.map { $0.heartRate.map { $0.time / 1000 } }
        for summary in summaries.compactMap({ try? WorkoutSummary($0) }) {
            workouts += 1
            if summary.averageHeartRate != nil { withAverage += 1 }
            let length = summary.totalSeconds ?? 0
            // Within a minute of the start.
            guard
                let detail = times.first(where: { ($0.first).map { abs($0 - summary.startTime) <= 60 } ?? false })
            else { continue }
            withDetail += 1
            if detail.count * 5 >= length { dense += 1 }
        }
    }

    var line: String {
        "workouts: \(workouts), \(withDetail) with a detail from the same time, \(dense) with dense heart rate, "
            + "\(withAverage) with an average"
    }
}
