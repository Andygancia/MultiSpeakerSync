import Foundation

/// Audio path for one speaker output: ring buffer (which doubles as the
/// circular-buffer delay line), variable-ratio resampler with drift control,
/// gain/mute with a per-block linear ramp, and a peak meter.
///
/// Threading contract:
/// - `push`: capture thread only (ring producer).
/// - `render`: this output's IO thread only (ring consumer; owns resampler,
///   drift controller, priming state and gain ramp).
/// - `delayMs`, `volume`, `masterVolume`, `isMuted`, `readPeak()`, `fillMs`, `underrunCount`:
///   any thread (lock-free atomics / snapshots).
///
/// The output latency is held at `baseLatencyMs + delayMs` worth of input
/// frames in the ring. `push` and `render` perform no allocation and take no locks.
public final class OutputPipeline: @unchecked Sendable {
    public let deviceUID: String
    public let inputSampleRate: Double
    public let outputSampleRate: Double

    // Drift-controller gains, tuned so a 0.1% clock skew stays locked within
    // ~6.6 ms of the target in the 512-frame simulation, whose block quantization
    // alone swings the measured fill by up to 10.7 ms (see testClockSkewStaysLocked).
    static let driftKp = 4e-6
    static let driftKi = 4e-9

    private let ring: StereoRingBuffer
    private let resampler: SincResampler
    private let scratch: UnsafeMutablePointer<Float>
    private let nominalRatio: Double
    private let jumpFrames: Int

    private let delayStore = RTAtomicFloat(0)
    private let volumeStore = RTAtomicFloat(1)
    private let masterStore = RTAtomicFloat(1)
    private let mutedStore = RTAtomicBool(false)
    private let peakStore = RTAtomicFloat(0)

    // Render-thread state.
    private var drift: DriftController
    private var primed = false
    private var previousGain: Float = 1

    public init(deviceUID: String, inputSampleRate: Double, outputSampleRate: Double) {
        precondition(inputSampleRate.isFinite && inputSampleRate > 0, "invalid input sample rate")
        precondition(outputSampleRate.isFinite && outputSampleRate > 0, "invalid output sample rate")
        self.deviceUID = deviceUID
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        nominalRatio = inputSampleRate / outputSampleRate
        jumpFrames = DelayMath.frames(forMs: EngineConfig.jumpThresholdMs, sampleRate: inputSampleRate)

        let capacityMs = DelayMath.maxDelayMs + EngineConfig.baseLatencyMs + EngineConfig.ringHeadroomMs
        ring = StereoRingBuffer(minimumCapacityFrames: DelayMath.frames(forMs: capacityMs, sampleRate: inputSampleRate))
        resampler = SincResampler(maxOutputFrames: EngineConfig.maxIOFrames,
                                  nominalRatio: inputSampleRate / outputSampleRate)

        let scratchCount = EngineConfig.maxIOFrames * StereoRingBuffer.channels
        scratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchCount)
        scratch.initialize(repeating: 0, count: scratchCount)

        let target = DelayMath.frames(forMs: EngineConfig.baseLatencyMs, sampleRate: inputSampleRate)
        drift = DriftController(targetFrames: target)
        drift.kp = Self.driftKp
        drift.ki = Self.driftKi
    }

    deinit {
        scratch.deallocate()
    }

    // MARK: UI side (any thread)

    /// Per-speaker delay, clamped with `DelayMath.clampDelayMs`.
    public var delayMs: Double {
        get { Double(delayStore.load()) }
        set { delayStore.store(Float(DelayMath.clampDelayMs(newValue))) }
    }

    /// Linear gain, clamped to 0...1 (NaN maps to 0).
    public var volume: Float {
        get { volumeStore.load() }
        set { volumeStore.store(newValue.isNaN ? 0 : min(max(newValue, 0), 1)) }
    }

    /// Global gain applied on top of `volume`, clamped to 0...1 (NaN maps to 0).
    public var masterVolume: Float {
        get { masterStore.load() }
        set { masterStore.store(newValue.isNaN ? 0 : min(max(newValue, 0), 1)) }
    }

    public var isMuted: Bool {
        get { mutedStore.load() }
        set { mutedStore.store(newValue) }
    }

    /// Highest absolute post-gain sample since the previous call; resets to 0.
    public func readPeak() -> Float { peakStore.exchange(0) }

    /// Current ring fill, in milliseconds of input audio.
    public var fillMs: Double {
        DelayMath.ms(forFrames: ring.availableFrames, sampleRate: inputSampleRate)
    }

    public var underrunCount: Int { ring.underrunCount }

    // MARK: Capture thread

    /// Appends interleaved stereo frames at the input sample rate.
    public func push(_ src: UnsafePointer<Float>, frames: Int) {
        ring.write(src, frames: frames)
    }

    // MARK: Output IO thread

    /// Renders `frames` frames of `channels`-channel interleaved audio into `dst`.
    public func render(into dst: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0 else { return }
        var done = 0
        while done < frames {
            let n = min(frames - done, EngineConfig.maxIOFrames)
            renderChunk(into: dst + done * channels, frames: n, channels: channels)
            done += n
        }
    }

    private func renderChunk(into dst: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        let delay = Double(delayStore.load())
        let target = DelayMath.frames(forMs: EngineConfig.baseLatencyMs + delay, sampleRate: inputSampleRate)
        drift.targetFrames = target
        var fill = ring.availableFrames

        // Too much buffered (e.g. delay decreased): jump straight to the target.
        if fill > target + jumpFrames {
            ring.discard(frames: fill - target)
            fill = ring.availableFrames
            resampler.reset()
            drift.reset()
        }
        // Far too little (e.g. delay increased): re-prime with silence.
        if primed && fill < target - jumpFrames {
            primed = false
        }

        var silentLead = 0
        let ratio: Double
        if primed {
            let r = nominalRatio * drift.update(fillFrames: fill)
            ratio = r.isFinite ? r : nominalRatio
        } else {
            // Start output inside the block where the fill reaches the target, so
            // the latency lands on the target with sub-block precision.
            let missingInput = Double(target - fill)
            if missingInput >= Double(frames) * nominalRatio {
                dst.update(repeating: 0, count: frames * channels)
                return
            }
            silentLead = min(max(Int((missingInput / nominalRatio).rounded()), 0), frames)
            primed = true
            resampler.reset()
            drift.reset()
            // Silent blocks skip the gain stage, so start the ramp from the current
            // setting rather than a stale gain (no burst on a muted output).
            previousGain = targetGain()
            ratio = nominalRatio
        }

        if silentLead > 0 {
            scratch.update(repeating: 0, count: silentLead * StereoRingBuffer.channels)
        }
        resampler.render(
            into: scratch + silentLead * StereoRingBuffer.channels,
            frames: frames - silentLead,
            ratio: ratio,
            source: ring
        )

        applyGainAndMap(into: dst, frames: frames, channels: channels)
    }

    /// Effective gain: 0 when muted, otherwise `volume * masterVolume`.
    private func targetGain() -> Float {
        mutedStore.load() ? 0 : volumeStore.load() * masterStore.load()
    }

    /// Applies the ramped gain to `scratch` in place, updates the peak meter and
    /// maps stereo onto the device's channel layout.
    private func applyGainAndMap(into dst: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        let gain = targetGain()
        let startGain = previousGain
        let step = (gain - startGain) / Float(frames)
        let last = frames - 1
        var blockPeak: Float = 0

        var i = 0
        while i < frames {
            let g = i == last ? gain : startGain + step * Float(i + 1)
            let l = scratch[2 * i] * g
            let r = scratch[2 * i + 1] * g
            blockPeak = max(blockPeak, max(abs(l), abs(r)))
            scratch[2 * i] = l
            scratch[2 * i + 1] = r
            i += 1
        }
        mapChannels(into: dst, frames: frames, channels: channels)
        previousGain = gain

        if blockPeak > peakStore.load() {
            peakStore.store(blockPeak)
        }
    }

    /// Writes stereo `scratch` to the device layout: 1 channel gets (L+R)/2;
    /// 2 or more get L, R on the first two channels and silence on the rest.
    private func mapChannels(into dst: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        var i = 0
        if channels == 1 {
            while i < frames {
                dst[i] = (scratch[2 * i] + scratch[2 * i + 1]) * 0.5
                i += 1
            }
        } else if channels == 2 {
            dst.update(from: scratch, count: frames * 2)
        } else {
            while i < frames {
                let o = dst + i * channels
                o[0] = scratch[2 * i]
                o[1] = scratch[2 * i + 1]
                var c = 2
                while c < channels { o[c] = 0; c += 1 }
                i += 1
            }
        }
    }
}
