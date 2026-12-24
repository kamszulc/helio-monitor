import Foundation

/// Heart rate during effort, second by second, without any stored state.
enum DemoHeartRate {
    /// - Parameter elapsed: Seconds since the start; past `duration` the heart is settling down again.
    static func workout(at elapsed: Int, duration: Int, resting: Double, target: Double, seed: UInt64) -> Double {
        let time = Double(min(elapsed, duration))
        let warmUp = 1 - exp(-time / 150)
        // Harder and easier stretches of about four minutes, harder towards the end.
        let effort = 9 * sin(time / 38) + 8 * (time / Double(max(duration, 1)) - 0.5)
        var value = resting + (target + effort - resting) * warmUp
        if elapsed > duration {
            value = resting + 12 + (value - resting - 12) * exp(-Double(elapsed - duration) / 95)
        }
        return value + wander(at: elapsed, every: 12, spread: 1.6, seed: seed)
    }

    static func rest(at elapsed: Int, resting: Double, seed: UInt64) -> Double {
        resting + wander(at: elapsed, every: 7, spread: 2.2, seed: seed)
    }

    /// Smooth noise: random values every `step` seconds with an even slope between them.
    private static func wander(at time: Int, every step: Int, spread: Double, seed: UInt64) -> Double {
        func value(_ index: Int) -> Double {
            var random = DemoRandom(seed: seed, stream: .live, index: index)
            return random.noise(spread)
        }
        let share = Double(time % step) / Double(step)
        return value(time / step) * (1 - share) + value(time / step + 1) * share
    }
}
