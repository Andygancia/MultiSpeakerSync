import Foundation
import RTAtomics

public enum EngineError: Error, Equatable {
    case tooManyOutputs, alreadyRunning, notRunning
}

extension EngineError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .tooManyOutputs: return "Puoi usare al massimo \(EngineConfig.maxOutputs) casse contemporaneamente."
        case .alreadyRunning: return "L'audio è già in esecuzione."
        case .notRunning: return "L'audio non è in esecuzione."
        }
    }
}

/// Captures one input (BlackHole, or a device-less generator) and fans it out to
/// up to `EngineConfig.maxOutputs` per-speaker `OutputPipeline`s.
///
/// Threading: all methods and setters are control-thread calls (normally main).
/// The capture callback reads only the preallocated fan-out slots and atomics.
///
/// Fan-out: 8 preallocated slots, each an atomic 64-bit cell holding the bit pattern
/// of an `Unmanaged<OutputPipeline>` pointer (0 = empty). The capture thread pushes
/// to every non-empty slot. `removeOutput` empties the slot, stops the output IO and
/// releases the pipeline 250 ms later on the main queue, so a capture callback still
/// in flight never holds a dangling pointer.
public final class AudioEngine {
    public enum Source: Equatable { case capture, testClick }

    /// Delay before a removed pipeline's retain is dropped.
    static let releaseDelaySeconds = 0.25
    /// Rate of the device-less generator used when there is no capture device.
    public static let generatorSampleRate: Double = 48_000

    public private(set) var isRunning = false
    /// Capture device's nominal rate, or `generatorSampleRate` for the generator.
    /// Pipelines are created at this rate; outputs added while stopped are re-created
    /// at the capture rate by `start` if it differs.
    public private(set) var inputSampleRate: Double = AudioEngine.generatorSampleRate

    /// Global gain applied to every output (clamped to 0...1, NaN maps to 0).
    /// New outputs, including those re-created by `start`, inherit it.
    public var masterVolume: Float = 1 {
        didSet {
            masterVolume = masterVolume.isNaN ? 0 : min(max(masterVolume, 0), 1)
            for entry in outputs.values { entry.pipeline.masterVolume = masterVolume }
        }
    }

    /// Atomic flag read by the capture thread; `.testClick` replaces the input with clicks.
    public var source: Source {
        get { fanOut.clickActive.load() ? .testClick : .capture }
        set { fanOut.clickActive.store(newValue == .testClick) }
    }

    public var clickIntervalMs: Double {
        get { Double(fanOut.clickIntervalMs.load()) }
        set { fanOut.clickIntervalMs.store(Float(newValue)) }
    }

    private let system: AudioSystem
    private let fanOut = FanOut()
    private var captureHandle: IOHandle?
    /// Control-thread bookkeeping only; never read from callbacks.
    private var outputs: [String: OutputEntry] = [:]

    public init(system: AudioSystem) {
        self.system = system
    }

    deinit {
        stop()
    }

    public func start(captureUID: String?) throws {
        guard !isRunning else { throw EngineError.alreadyRunning }
        var rate = Self.generatorSampleRate
        if let uid = captureUID {
            guard let device = system.devices().first(where: { $0.uid == uid }) else {
                throw AudioSystemError.deviceNotFound(uid)
            }
            if device.nominalSampleRate.isFinite, device.nominalSampleRate > 0 {
                rate = device.nominalSampleRate
            }
        }
        inputSampleRate = rate
        try recreateOutputs(atInputRate: rate)
        // Fresh per-run state, so a late callback from a previous run cannot race it.
        let state = CaptureState(fanOut: fanOut, sampleRate: rate)
        let callback: InputCallback = { data, frames, channels in
            state.process(data, frames: frames, channels: channels)
        }
        if let uid = captureUID {
            captureHandle = try system.startInput(uid: uid, callback: callback)
        } else {
            captureHandle = try system.startGenerator(sampleRate: Self.generatorSampleRate, callback: callback)
        }
        isRunning = true
    }

    /// Outputs added while stopped were built for the previous input rate: tear them down
    /// and re-add them (same uid and output rate) keeping delay, volume and mute.
    private func recreateOutputs(atInputRate rate: Double) throws {
        let stale = outputs.values.filter { $0.pipeline.inputSampleRate != rate }
        for entry in stale {
            let old = entry.pipeline
            removeOutput(uid: old.deviceUID)
            let pipeline = try addOutput(uid: old.deviceUID, outputSampleRate: old.outputSampleRate)
            pipeline.delayMs = old.delayMs
            pipeline.volume = old.volume
            pipeline.isMuted = old.isMuted
        }
    }

    /// Stops capture and every output; the caller re-adds outputs after the next `start`.
    public func stop() {
        if let handle = captureHandle {
            system.stop(handle)
            captureHandle = nil
        }
        for uid in Array(outputs.keys) {
            removeOutput(uid: uid)
        }
        isRunning = false
    }

    /// Creates the pipeline, publishes it to a free fan-out slot and starts the device
    /// output rendering from it. Returns the existing pipeline if `uid` is already added.
    @discardableResult
    public func addOutput(uid: String, outputSampleRate: Double) throws -> OutputPipeline {
        if let existing = outputs[uid] { return existing.pipeline }
        let used = Set(outputs.values.map(\.slot))
        guard let slot = (0..<EngineConfig.maxOutputs).first(where: { !used.contains($0) }) else {
            throw EngineError.tooManyOutputs
        }
        let pipeline = OutputPipeline(deviceUID: uid, inputSampleRate: inputSampleRate,
                                      outputSampleRate: outputSampleRate)
        pipeline.masterVolume = masterVolume
        let retained = Unmanaged.passRetained(pipeline)
        fanOut.publish(retained, in: slot)
        do {
            let handle = try system.startOutput(uid: uid) { [pipeline] dst, frames, channels in
                pipeline.render(into: dst, frames: frames, channels: channels)
            }
            outputs[uid] = OutputEntry(slot: slot, handle: handle, pipeline: pipeline, retained: retained)
            return pipeline
        } catch {
            fanOut.clear(slot: slot)
            Self.releaseLater(retained)
            throw error
        }
    }

    public func removeOutput(uid: String) {
        guard let entry = outputs.removeValue(forKey: uid) else { return }
        fanOut.clear(slot: entry.slot)
        system.stop(entry.handle)
        Self.releaseLater(entry.retained)
    }

    public func pipeline(for uid: String) -> OutputPipeline? {
        outputs[uid]?.pipeline
    }

    /// Highest absolute input sample (stereo-converted) since the previous call; resets to 0.
    public func readInputPeak() -> Float {
        fanOut.inputPeak.exchange(0)
    }

    private static func releaseLater(_ retained: Unmanaged<OutputPipeline>) {
        DispatchQueue.main.asyncAfter(deadline: .now() + releaseDelaySeconds) {
            retained.release()
        }
    }
}

private struct OutputEntry {
    let slot: Int
    let handle: IOHandle
    let pipeline: OutputPipeline
    let retained: Unmanaged<OutputPipeline>
}

/// Engine-lifetime state shared between the control thread and every capture run:
/// the fan-out slots and the atomics. Lock-free on both sides.
private final class FanOut: @unchecked Sendable {
    let clickActive = RTAtomicBool(false)
    let clickIntervalMs = RTAtomicFloat(1_000)
    let inputPeak = RTAtomicFloat(0)
    let slots: UnsafeMutablePointer<rt_atomic_i64>

    init() {
        slots = .allocate(capacity: EngineConfig.maxOutputs)
        slots.initialize(repeating: rt_atomic_i64(), count: EngineConfig.maxOutputs)
        for i in 0..<EngineConfig.maxOutputs { rt_i64_store(slots + i, 0) }
    }

    /// Published retains are dropped by `AudioEngine.stop()` (via `removeOutput`) before this runs.
    deinit {
        slots.deinitialize(count: EngineConfig.maxOutputs)
        slots.deallocate()
    }

    /// Control thread. The slot takes over `retained`; the engine releases it after `clear`.
    func publish(_ retained: Unmanaged<OutputPipeline>, in slot: Int) {
        rt_i64_store(slots + slot, Int64(Int(bitPattern: retained.toOpaque())))
    }

    /// Control thread. Empties the slot; does not release (see `AudioEngine.releaseLater`).
    func clear(slot: Int) {
        rt_i64_store(slots + slot, 0)
    }
}

/// Per-run capture state, created by `start` and preallocated: the capture callback
/// (owned by the audio system) captures this, never the engine. After construction
/// only the capture thread touches its mutable fields.
private final class CaptureState: @unchecked Sendable {
    private let fanOut: FanOut
    private let slots: UnsafeMutablePointer<rt_atomic_i64>
    private let clickActive: RTAtomicBool
    private let clickIntervalMs: RTAtomicFloat
    private let inputPeak: RTAtomicFloat
    private let stereo: UnsafeMutablePointer<Float>
    private var click: ClickGenerator
    private var wasClicking = false

    init(fanOut: FanOut, sampleRate: Double) {
        self.fanOut = fanOut
        slots = fanOut.slots
        clickActive = fanOut.clickActive
        clickIntervalMs = fanOut.clickIntervalMs
        inputPeak = fanOut.inputPeak
        click = ClickGenerator(sampleRate: sampleRate, intervalMs: Double(fanOut.clickIntervalMs.load()))
        let count = EngineConfig.maxIOFrames * 2
        stereo = .allocate(capacity: count)
        stereo.initialize(repeating: 0, count: count)
    }

    deinit {
        stereo.deallocate()
    }

    /// Capture thread: convert to stereo (or replace with clicks), meter, fan out.
    func process(_ data: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0 else { return }
        let clicking = clickActive.load()
        if clicking {
            if !wasClicking { click.reset() }
            let interval = Double(clickIntervalMs.load())
            if interval != click.intervalMs { click.intervalMs = interval }
        }
        wasClicking = clicking

        var peak: Float = 0
        var done = 0
        while done < frames {
            let n = min(frames - done, EngineConfig.maxIOFrames)
            if clicking {
                click.render(into: stereo, frames: n)
            } else {
                toStereo(data + done * channels, frames: n, channels: channels)
            }
            var i = 0
            while i < 2 * n {
                peak = max(peak, abs(stereo[i]))
                i += 1
            }
            var slot = 0
            while slot < EngineConfig.maxOutputs {
                let bits = rt_i64_load(slots + slot)
                if bits != 0, let raw = UnsafeMutableRawPointer(bitPattern: Int(bits)) {
                    Unmanaged<OutputPipeline>.fromOpaque(raw).takeUnretainedValue().push(stereo, frames: n)
                }
                slot += 1
            }
            done += n
        }
        if peak > inputPeak.load() { inputPeak.store(peak) }
    }

    /// 1 channel → duplicated to L/R; 2 or more → the first two; 0 → silence.
    private func toStereo(_ src: UnsafePointer<Float>, frames: Int, channels: Int) {
        var i = 0
        if channels == 2 {
            stereo.update(from: src, count: frames * 2)
        } else if channels == 1 {
            while i < frames {
                stereo[2 * i] = src[i]
                stereo[2 * i + 1] = src[i]
                i += 1
            }
        } else if channels > 2 {
            while i < frames {
                stereo[2 * i] = src[i * channels]
                stereo[2 * i + 1] = src[i * channels + 1]
                i += 1
            }
        } else {
            stereo.update(repeating: 0, count: frames * 2)
        }
    }
}
