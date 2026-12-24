import Testing

@testable import HelioAnalytics

struct WorkoutRecordingTests {
    private let start = 1_000_000
    private let maximum = MaximumHeartRate(tested: 200)!

    /// Counts the way a live screen would, one reading at a time.
    private struct Live {
        var recording: WorkoutRecording
        var times: ZoneTimes

        mutating func read(_ range: Range<Int>, _ bpm: Double) {
            for time in range where recording.add(Sample(time: time, value: bpm)) {
                times.add(Sample(time: time, value: bpm))
            }
        }

        mutating func pause(at time: Int) {
            recording.pause(at: time)
            times.interrupt()
        }
    }

    /// `#expect` cannot call a mutating method.
    private func add(_ time: Int, _ bpm: Double, to recording: inout WorkoutRecording) -> Bool {
        recording.add(Sample(time: time, value: bpm))
    }

    @Test func savedFiguresAreTheLiveOnes() throws {
        var live = Live(recording: WorkoutRecording(start: start), times: ZoneTimes(maximum: maximum))
        live.read(start..<start + 300, 125)
        live.pause(at: start + 300)
        // Readings go on during a pause, but they are not the workout.
        live.read(start + 300..<start + 400, 90)
        live.recording.resume(at: start + 400)
        live.read(start + 400..<start + 700, 165)
        // Two minutes out of range.
        live.read(start + 820..<start + 1000, 185)

        let input = live.recording.input(at: start + 1000)
        let figures = WorkoutFigures(input, maximum: maximum)
        #expect(figures.zones == ZoneTimes(input, maximum: maximum))
        for zone in HeartRateZone.allCases {
            #expect(figures.zones?.seconds(in: zone) == live.times.seconds(in: zone))
        }
        #expect(figures.zones?.seconds(in: .two) == 299)
        #expect(figures.activeSeconds == 900)
        #expect(figures.pausedSeconds == 100)
        #expect(figures.gaps == [start + 699..<start + 820])
        #expect(figures.missingSeconds == figures.activeSeconds - live.times.measuredSeconds)
        #expect((115...120).contains(figures.missingSeconds))
        #expect(figures.highestHeartRate == 185)
        let average = try #require(figures.averageHeartRate)
        #expect(abs(average - 154.23) < 0.01, "\(average)")
    }

    @Test func nothingMeasuredIsNotZero() {
        let recording = WorkoutRecording(start: start)
        let figures = WorkoutFigures(recording.input(at: start + 60), maximum: nil)
        #expect(figures.averageHeartRate == nil && figures.highestHeartRate == nil && figures.zones == nil)
        #expect(figures.activeSeconds == 60 && figures.missingSeconds == 60)
        #expect(figures.gaps == [start..<start + 60])
    }

    @Test func withoutAMaximumOnlyTheZonesAreMissing() {
        var recording = WorkoutRecording(start: start)
        for time in start..<start + 100 { #expect(add(time, 120, to: &recording)) }
        let figures = WorkoutFigures(recording.input(at: start + 100), maximum: nil)
        #expect(figures.zones == nil && figures.measuredSeconds == 99 && figures.gaps.isEmpty)
    }

    @Test func oddReadingsAndPausesInTheSameSecond() {
        var recording = WorkoutRecording(start: start)
        #expect(!add(start - 1, 120, to: &recording))
        #expect(!add(start, 0, to: &recording))
        #expect(add(start, 120, to: &recording))
        #expect(!add(start, 121, to: &recording))
        recording.pause(at: start)
        recording.pause(at: start + 9)
        #expect(recording.pausedSince == start + 1)
        recording.resume(at: start)
        #expect(recording.pauses == [start + 1..<start + 2])
        #expect(!add(start + 1, 120, to: &recording))
        #expect(add(start + 2, 120, to: &recording))
        #expect(recording.lastSign == start + 3)
    }

    @Test func aPauseAtTheEndIsCutOff() {
        var recording = WorkoutRecording(start: start)
        recording.pause(at: start + 50)
        let input = recording.input(at: start + 5000)
        #expect(input.end == start + 50 && input.pauses.isEmpty)
    }
}
