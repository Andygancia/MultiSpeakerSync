import Foundation

/// Periodic test click: a sine burst at `frequency` with an exponential decay
/// envelope (3 ms time constant), `durationMs` long, starting at frame 0 and then
/// every `intervalMs`. The oscillator phase restarts at every click; the output is
/// exactly zero between bursts. `render` is real-time safe (no allocation).
public struct ClickGenerator {
    /// Envelope time constant.
    public static let decayMs: Double = 3

    public let sampleRate: Double
    public let frequency: Double
    public let durationMs: Double
    public let amplitude: Float
    /// Click period. Changing it keeps the current position unless it falls past the new period.
    public var intervalMs: Double {
        didSet { intervalFrames = Self.frames(intervalMs, sampleRate) }
    }

    private var intervalFrames: Int
    private let burstFrames: Int
    private let decayFrames: Double
    private let phaseIncrement: Double
    private var position = 0

    public init(sampleRate: Double, intervalMs: Double = 1_000, frequency: Double = 1_000,
                durationMs: Double = 15, amplitude: Float = 0.8) {
        precondition(sampleRate.isFinite && sampleRate > 0, "invalid sample rate")
        self.sampleRate = sampleRate
        self.intervalMs = intervalMs
        self.frequency = frequency
        self.durationMs = durationMs
        self.amplitude = amplitude
        intervalFrames = Self.frames(intervalMs, sampleRate)
        burstFrames = max(0, Int((durationMs * sampleRate / 1_000).rounded()))
        decayFrames = Self.decayMs * sampleRate / 1_000
        phaseIncrement = 2 * Double.pi * frequency / sampleRate
    }

    /// Restarts the sequence: the next rendered frame is the start of a click.
    public mutating func reset() {
        position = 0
    }

    /// Writes `frames` stereo interleaved frames (L == R) into `dst`.
    public mutating func render(into dst: UnsafeMutablePointer<Float>, frames: Int) {
        var i = 0
        while i < frames {
            var sample: Float = 0
            if position < burstFrames {
                let n = Double(position)
                sample = amplitude * Float(exp(-n / decayFrames) * sin(phaseIncrement * n))
            }
            dst[2 * i] = sample
            dst[2 * i + 1] = sample
            position += 1
            if position >= intervalFrames { position = 0 }
            i += 1
        }
    }

    private static func frames(_ ms: Double, _ rate: Double) -> Int {
        let value = ms * rate / 1_000
        return value.isFinite ? max(1, Int(value.rounded())) : 1
    }
}
