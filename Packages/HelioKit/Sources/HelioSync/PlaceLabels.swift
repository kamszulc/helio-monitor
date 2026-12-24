import Foundation
import HelioProtocol
import HelioStore

/// Finds out where a training was. Rather no answer than a guess.
public struct PlaceMatcher: Sendable {
    /// Metres. A worse position could be anywhere in the neighbourhood.
    static let worstAccuracy = 150.0
    /// A visit counts when it covers at least this part of the training, so the way home does not.
    static let visitShare = 0.5
    /// Seconds. A visit without an end counts for no longer: iOS probably missed the departure.
    static let longestOpenVisit = 86_400
    /// Seconds. The position is read once the workout has started, but the strap may notice it later.
    static let readingMargin = 300

    private let places: [WorkoutPlace]

    public init(_ places: [WorkoutPlace]) { self.places = places.filter { $0.coordinate != nil } }

    /// The nearest place in reach. Nil when the position is too rough, no place is there, or a place of another kind
    /// could be nearer within `accuracy`.
    public func place(at coordinate: Coordinate, accuracy: Double) -> WorkoutPlace? {
        guard (0...Self.worstAccuracy).contains(accuracy) else { return nil }
        let possible = places.compactMap { place in
            place.coordinate.map { (place: place, distance: $0.distance(to: coordinate)) }
        }
        .filter { $0.distance <= $0.place.radius + accuracy }
        .sorted { $0.distance < $1.distance }
        guard let nearest = possible.first else { return nil }
        // An error of the position makes one distance shorter and the other longer.
        let isClear = possible.allSatisfy {
            $0.place.kind == nearest.place.kind || $0.distance - nearest.distance > 2 * accuracy
        }
        return isClear ? nearest.place : nil
    }

    /// - Parameter stays: Of `TimedStay.all(_:now:)`.
    func place(during training: Range<Int>, stays: [TimedStay]) -> WorkoutPlace? {
        let half = Double(training.count) * Self.visitShare
        let longest = stays.map { ($0.stay, $0.time.clamped(to: training).count) }
            .filter { $0.1 > 0 && Double($0.1) >= half }
            .max { $0.1 < $1.1 }
        if let longest { return place(at: longest.0.coordinate, accuracy: longest.0.accuracy) }

        let found = stays.filter { reading in
            // A visit knows more than one reading at its beginning, for example when a run starts at home.
            reading.isReading && reading.touches(training)
                && !stays.contains { !$0.isReading && $0.time.contains(reading.stay.arrival) }
        }.map { place(at: $0.stay.coordinate, accuracy: $0.stay.accuracy) }
        guard let first = found.first, found.allSatisfy({ $0?.id == first?.id }) else { return nil }
        return first
    }
}

/// A stay with an end.
struct TimedStay {
    let id: Int64
    let stay: Stay
    /// Empty for one reading.
    let time: Range<Int>

    var isReading: Bool { stay.departure == stay.arrival }

    /// Whether it says anything about the training, also that it was elsewhere.
    func touches(_ training: Range<Int>) -> Bool {
        let near = training.lowerBound - PlaceMatcher.readingMargin..<training.upperBound
        return isReading ? near.contains(stay.arrival) : time.overlaps(near)
    }

    /// - Parameters:
    ///   - stays: In order of arrival.
    ///   - now: The end of a visit that is not over.
    static func all(_ stays: [StoredStay], now: Int) -> [TimedStay] {
        // Who arrived somewhere else has left.
        var next: Int?
        return stays.reversed().map { stored in
            let stay = stored.stay
            let end = stay.departure ?? min(next ?? now, now, stay.arrival + PlaceMatcher.longestOpenVisit)
            if stay.departure != stay.arrival { next = stay.arrival }
            return TimedStay(id: stored.id, stay: stay, time: stay.arrival..<max(stay.arrival, end))
        }.reversed()
    }
}

/// A training of the phone or the strap with what `updateKinds` needs to know.
private struct Labelled {
    let time: Range<Int>
    /// Of every record.
    let labels: [[WorkoutKindLabel]]
    let reference: WorkoutReference
    /// Nil also when it is not a historical one.
    let hourKind: WorkoutKind?

    func isKnown(_ kind: WorkoutKind?, _ source: WorkoutKindLabel.Source) -> Bool {
        labels.allSatisfy { labels in labels.first { $0.source == source }?.kind == kind }
    }
}

extension HelioDatabase {
    /// Stays that belong to no training are deleted after this many days. The strap may be synced only days later.
    static let stayDays = 7

    /// Gives trainings the kind of the place they were at, with the source `place`, and historical ones also the kind
    /// of the hour they started at, with the source `hour`. Neither makes a training out of what the strap recorded;
    /// they only name those on the list. Without a stay a training keeps the label of its place.
    ///
    /// Call it after anything that changes trainings, stays, places or hours. It looks at every training, however old.
    public func updateKinds(now: Date = .now) async throws {
        let now = Int(now.timeIntervalSince1970)
        let stored = try await stays()
        let firstRun = try await firstRun()
        let firstDays = [stored.first.map { $0.stay.arrival / 86_400 }, try await firstWorkoutDay()?.number]
        guard let first = firstDays.compactMap(\.self).min() else { return }
        let matcher = PlaceMatcher(try await places())
        let hours = HourRules(try await hourRules())
        // One more day on both sides, whatever the time zone was.
        let days = CalendarDay(number: first - 1)...CalendarDay(number: max(first, now / 86_400) + 1)
        func hourKind(_ start: Int, utcOffset: Int) -> WorkoutKind? {
            start < firstRun ? hours.answer(at: start, utcOffset: utcOffset)?.kind : nil
        }
        var trainings: [Labelled] = []
        let phones = try await phoneWorkouts(in: days)
        for phone in phones {
            trainings.append(
                Labelled(
                    time: phone.start..<max(phone.start + 1, phone.end), labels: [phone.labels],
                    reference: .phone(phone.workout.startTime),
                    hourKind: hourKind(phone.start, utcOffset: phone.workout.utcOffset)))
        }
        for strap in try await strapTrainings(in: days).trainings {
            let time = strap.start..<max(strap.start + 1, strap.training.end ?? strap.start)
            // The strap may notice later what the phone recorded from the start.
            let phone = phones.workout(recordedFrom: strap.training.recordedStart, to: strap.training.recordedEnd)
            trainings.append(
                Labelled(
                    time: time, labels: strap.records.map(\.labels), reference: strap.reference,
                    hourKind: hourKind(
                        phone?.start ?? strap.start,
                        utcOffset: phone?.workout.utcOffset ?? strap.records[0].summary.utcOffset)))
        }

        let timed = TimedStay.all(stored, now: now)
        var touched = Set<Int64>()
        for training in trainings {
            if !training.isKnown(training.hourKind, .hour) {
                try await setKind(training.hourKind, source: .hour, of: training.reference)
            }
            let near = timed.filter { $0.touches(training.time) }
            guard !near.isEmpty else { continue }
            touched.formUnion(near.map(\.id))
            let kind = matcher.place(during: training.time, stays: near)?.kind
            if !training.isKnown(kind, .place) {
                try await setKind(kind, source: .place, of: training.reference)
            }
        }

        let old = now - Self.stayDays * 86_400
        let settled = stored.filter {
            !$0.isKept && ($0.stay.departure ?? $0.stay.arrival) < old
        }
        try await updateStays(
            keep: settled.map(\.id).filter(touched.contains), delete: settled.map(\.id).filter { !touched.contains($0) }
        )
    }

    /// Where a training was. Nil: nobody knows, or at none of the user's places.
    public func place(during training: Range<Int>, now: Date = .now) async throws -> WorkoutPlace? {
        let stays = TimedStay.all(try await stays(), now: Int(now.timeIntervalSince1970))
        return PlaceMatcher(try await places()).place(during: training, stays: stays)
    }
}
