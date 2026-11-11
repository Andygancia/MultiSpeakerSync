import Foundation

/// Device-less input source: a dedicated `.userInteractive` thread that delivers
/// 256-frame blocks of stereo silence at `sampleRate`, paced against the system
/// clock. Used by `CoreAudioSystem.startGenerator` (click test without BlackHole).
///
/// `start`/`stop` are control-thread calls. `stop` waits for the thread to exit,
/// so no callback runs after it returns; never call it from inside the callback.
public final class TimerDrivenInput {
    public static let blockFrames = 256
    public static let channels = 2

    public let sampleRate: Double
    private let callback: InputCallback
    private var worker: Worker?

    public init(sampleRate: Double, callback: @escaping InputCallback) {
        precondition(sampleRate.isFinite && sampleRate > 0, "invalid sample rate")
        self.sampleRate = sampleRate
        self.callback = callback
    }

    deinit { stop() }

    public func start() {
        guard worker == nil else { return }
        let worker = Worker(sampleRate: sampleRate, callback: callback)
        self.worker = worker
        let thread = Thread { worker.run() }
        thread.name = "MultiSpeakerSync.TimerDrivenInput"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func stop() {
        guard let worker else { return }
        self.worker = nil
        worker.cancelled.store(true)
        worker.finished.wait()
    }
}

private final class Worker: @unchecked Sendable {
    /// Beyond this backlog (e.g. after the machine slept) the clock skips ahead instead of bursting.
    static let maxBacklogSeconds = 0.25

    let cancelled = RTAtomicBool(false)
    let finished = DispatchSemaphore(value: 0)
    private let sampleRate: Double
    private let callback: InputCallback

    init(sampleRate: Double, callback: @escaping InputCallback) {
        self.sampleRate = sampleRate
        self.callback = callback
    }

    func run() {
        let block = TimerDrivenInput.blockFrames
        let count = block * TimerDrivenInput.channels
        let silence = UnsafeMutablePointer<Float>.allocate(capacity: count)
        silence.initialize(repeating: 0, count: count)
        defer {
            silence.deallocate()
            finished.signal()
        }

        let start = DispatchTime.now().uptimeNanoseconds
        var delivered = 0
        while !cancelled.load() {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            let due = Int(elapsed * sampleRate)
            if due - delivered > Int(Self.maxBacklogSeconds * sampleRate) {
                delivered = due - block
            }
            while delivered + block <= due && !cancelled.load() {
                callback(UnsafePointer(silence), block, TimerDrivenInput.channels)
                delivered += block
            }
            let nextDue = Double(delivered + block) / sampleRate
            Thread.sleep(forTimeInterval: min(max(nextDue - elapsed, 0.0005), 0.02))
        }
    }
}
