import Foundation

/// Pure delay helpers used by the per-speaker delay pipeline.
/// Dictionary keys are device UIDs.
public enum DelayMath {
    /// Largest delay a speaker output can be set to.
    public static let maxDelayMs: Double = 2_000

    /// Clamps a delay into `0...maxDelayMs`. NaN maps to 0.
    public static func clampDelayMs(_ ms: Double) -> Double {
        if ms.isNaN { return 0 }
        return min(max(ms, 0), maxDelayMs)
    }

    /// Converts milliseconds to a whole number of frames, rounded to nearest.
    /// Pure conversion with no delay cap. Returns 0 for non-finite or
    /// non-positive input, so it never traps and never returns negative.
    public static func frames(forMs ms: Double, sampleRate: Double) -> Int {
        guard ms.isFinite, sampleRate.isFinite, ms > 0, sampleRate > 0 else { return 0 }
        return Int((ms * sampleRate / 1_000).rounded(.toNearestOrAwayFromZero))
    }

    /// Converts a frame count to milliseconds.
    public static func ms(forFrames frames: Int, sampleRate: Double) -> Double {
        Double(frames) * 1_000 / sampleRate
    }

    /// Shifts all delays so the smallest becomes 0.
    public static func normalized(_ delaysMs: [String: Double]) -> [String: Double] {
        guard let minimum = delaysMs.values.min() else { return [:] }
        return delaysMs.mapValues { $0 - minimum }
    }

    /// Delays that align every device to the slowest one (highest latency).
    /// Each result is clamped with `clampDelayMs`.
    public static func suggestedDelays(latenciesMs: [String: Double]) -> [String: Double] {
        guard let slowest = latenciesMs.values.max() else { return [:] }
        return latenciesMs.mapValues { clampDelayMs(slowest - $0) }
    }
}
