import Foundation

/// Variable-ratio stereo resampler using 4-point cubic Hermite (Catmull-Rom)
/// interpolation. Pulls interleaved stereo Float32 frames from a `StereoRingBuffer`.
///
/// `ratio` is input frames consumed per output frame
/// (`inputRate / outputRate * driftCorrection`), clamped to 0.25...4.
///
/// Scratch layout per render: `historyFrames` carried frames followed by the
/// newly pulled frames. Output frame `j` sits at integer position `k` and
/// fractional phase `t`; it interpolates between `buf[k+1]` (y1) and `buf[k+2]`
/// (y2) using `buf[k]` (y0) and `buf[k+3]` (y3). At ratio 1 this reproduces the
/// input delayed by `latencyFrames`.
///
/// `render` performs no allocation. Single consumer thread only.
public final class HermiteResampler: @unchecked Sendable {
    /// Delay in output frames at unity ratio (the y1 tap sits 3 frames behind the newest input).
    public static let latencyFrames = 3

    private static let historyFrames = 4
    private static let minRatio = 0.25
    private static let maxRatio = 4.0

    private let maxOutputFrames: Int
    private let scratch: UnsafeMutablePointer<Float>
    private var phase: Double = 0

    public init(maxOutputFrames: Int) {
        precondition(maxOutputFrames > 0)
        self.maxOutputFrames = maxOutputFrames
        let count = (maxOutputFrames * 4 + 8) * 2
        scratch = UnsafeMutablePointer<Float>.allocate(capacity: count)
        scratch.initialize(repeating: 0, count: count)
    }

    deinit {
        scratch.deallocate()
    }

    /// Clears history and fractional phase (history becomes silence).
    public func reset() {
        phase = 0
        let h = Self.historyFrames * 2
        for i in 0..<h { scratch[i] = 0 }
    }

    /// Renders `frames` output frames into `out` (interleaved stereo).
    public func render(into out: UnsafeMutablePointer<Float>, frames: Int, ratio: Double, source: StereoRingBuffer) {
        precondition(frames <= maxOutputFrames, "frames exceeds maxOutputFrames")
        if frames <= 0 { return }
        let r = min(max(ratio, Self.minRatio), Self.maxRatio)
        let h = Self.historyFrames

        let end = phase + Double(frames) * r
        let needed = Int(end.rounded(.down))
        if needed > 0 {
            _ = source.read(into: scratch + h * 2, frames: needed)
        }

        let buf = scratch
        for j in 0..<frames {
            let pos = phase + Double(j) * r
            let k = Int(pos.rounded(.down))
            let t = Float(pos - Double(k))
            let base = k * 2
            for c in 0..<2 {
                let y0 = buf[base + c]
                let y1 = buf[base + 2 + c]
                let y2 = buf[base + 4 + c]
                let y3 = buf[base + 6 + c]
                let c1 = 0.5 * (y2 - y0)
                let c2 = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3
                let c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
                out[j * 2 + c] = ((c3 * t + c2) * t + c1) * t + y1
            }
        }

        // Carry the last `h` frames (indices needed ..< needed + h) to the front.
        let src = scratch + needed * 2
        for i in 0..<(h * 2) { scratch[i] = src[i] }
        phase = end - Double(needed)
    }
}
