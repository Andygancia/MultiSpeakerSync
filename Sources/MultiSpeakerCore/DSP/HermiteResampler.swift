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

    @inline(__always)
    private static func hermite(_ y0: Float, _ y1: Float, _ y2: Float, _ y3: Float, _ t: Float) -> Float {
        let c1 = 0.5 * (y2 - y0)
        let c2 = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3
        let c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
        return ((c3 * t + c2) * t + c1) * t + y1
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

        var j = 0
        while j < frames {
            let pos = phase + Double(j) * r
            let k = Int(pos.rounded(.down))
            let t = Float(pos - Double(k))
            let p = scratch + k * 2
            let o = out + j * 2
            o[0] = Self.hermite(p[0], p[2], p[4], p[6], t)
            o[1] = Self.hermite(p[1], p[3], p[5], p[7], t)
            j += 1
        }

        // Carry the last `h` frames (indices needed ..< needed + h) to the front.
        let src = scratch + needed * 2
        for i in 0..<(h * 2) { scratch[i] = src[i] }
        phase = end - Double(needed)
    }
}
