import HelioStore

extension Sequence<StoredPhoneWorkout> {
    /// Two recordings are one workout when they share at least this part of the shorter one.
    private static var sameWorkoutShare: Double { 0.5 }

    /// The phone workout that a recording of the strap belongs to. Nil: none.
    ///
    /// - Parameter end: Of the recording. Without a known one it belongs where it started.
    public func workout(recordedFrom start: Int, to end: Int?) -> StoredPhoneWorkout? {
        let time = start..<Swift.max(start + 1, end ?? start)
        let shared = map { phone in
            let recorded = phone.workout.startTime..<Swift.max(phone.workout.startTime + 1, phone.endTime)
            let overlap = recorded.clamped(to: time).count
            let share = Double(overlap) / Double(Swift.min(recorded.count, time.count))
            return (phone: phone, overlap: share >= Self.sameWorkoutShare ? overlap : 0)
        }.max { $0.overlap < $1.overlap }
        return shared.flatMap { $0.overlap > 0 ? $0.phone : nil }
    }
}
