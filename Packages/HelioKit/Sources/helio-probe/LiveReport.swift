import Foundation
import HelioProtocol

/// How the live heart rate behaved, without the values.
struct LiveReport: Equatable {
    var samples = 0
    var readings = 0
    var outOfRange = 0
    var firstAfter: Double?
    var longestGap = 0.0
    /// From the last sample to the end; small when the stream was alive all the time.
    var silenceAtEnd: Double?

    init(_ samples: [HeartRateSample], start: Date, end: Date) {
        self.samples = samples.count
        let values = samples.compactMap(\.bpm)
        readings = values.count
        outOfRange = values.count { !(30...220).contains($0) }
        firstAfter = samples.first?.date.timeIntervalSince(start)
        longestGap = zip(samples, samples.dropFirst()).map { $1.date.timeIntervalSince($0.date) }.max() ?? 0
        silenceAtEnd = samples.last.map { end.timeIntervalSince($0.date) }
    }

    var line: String {
        func seconds(_ value: Double?) -> String { value.map { String(format: "%.1f s", $0) } ?? "-" }
        return "live heart rate: \(samples) samples, \(readings) with a reading, \(outOfRange) outside 30-220, "
            + "first after \(seconds(firstAfter)), longest gap \(seconds(longestGap)), "
            + "silence at the end \(seconds(silenceAtEnd))"
    }
}

/// What `stream` delivers until `limit` or its end.
func collect<Element: Sendable>(
    _ stream: AsyncThrowingStream<Element, any Error>, for limit: Duration, atMost count: Int = .max
) async throws -> [Element] {
    try await withThrowingTaskGroup(of: [Element]?.self) { group in
        group.addTask {
            var elements: [Element] = []
            for try await element in stream {
                elements.append(element)
                if elements.count >= count { break }
            }
            return elements
        }
        group.addTask {
            // Cancelled when the stream ends first.
            try? await Task.sleep(for: limit)
            return nil
        }
        defer { group.cancelAll() }
        while let result = try await group.next() {
            if let result { return result }
            // The time is up; the collecting task ends normally and returns what it has.
            group.cancelAll()
        }
        return []
    }
}
