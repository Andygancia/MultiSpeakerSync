import Foundation

/// Fixed tuning values for the audio engine.
public enum EngineConfig {
    /// Latency every output runs at on top of its per-speaker delay.
    public static let baseLatencyMs: Double = 60
    /// Fill error beyond which an output jumps (discards or re-primes) instead of drifting.
    public static let jumpThresholdMs: Double = 20
    /// Extra ring capacity beyond the largest delay plus base latency.
    public static let ringHeadroomMs: Double = 500
    /// Largest number of simultaneous speaker outputs.
    public static let maxOutputs = 8
    /// Largest block a single resampler pass handles; larger renders are chunked.
    public static let maxIOFrames = 8_192
}
