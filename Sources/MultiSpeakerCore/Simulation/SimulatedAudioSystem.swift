import Foundation

/// In-memory `AudioSystem` with simulated devices, used by tests and by the app's
/// demo mode.
///
/// Every running stream (input, generator, output) has its own frame clock at
/// `nominalSampleRate × skew` and fires a 512-frame callback whenever its time is
/// due. Within one scheduling step inputs and generators fire before outputs.
///
/// - `.manual`: nothing runs on its own; `advance(seconds:)` steps a virtual clock
///   in 1 ms increments and runs the due callbacks synchronously on the caller's
///   thread. Output is recorded (`recordedOutput(uid:)`). Events are delivered to
///   `eventHandler` **synchronously** on the calling thread, so tests need no run loop.
/// - `.realtime`: one `.userInteractive` background thread ticks every 5 ms against
///   wall-clock time. Nothing is recorded. Events are delivered on the main queue.
///
/// Inputs deliver `inputSignal` (the generator delivers silence); outputs are handed a
/// zeroed buffer with the device's `outputChannels`.
public final class SimulatedAudioSystem: AudioSystem {
    public enum Clock { case manual, realtime }

    public static let blockFrames = 512
    public static let generatorUID = "sim.generator"
    static let manualStepSeconds = 0.001
    static let realtimeTickSeconds = 0.005

    public static let defaultDevices: [AudioDeviceInfo] = [
        AudioDeviceInfo(uid: BlackHoleConstants.captureUID, name: "BlackHole 2ch", transport: .virtual,
                        inputChannels: 2, outputChannels: 2, nominalSampleRate: 48_000, outputLatencyMs: 0),
        AudioDeviceInfo(uid: BlackHoleConstants.aggregateUID, name: BlackHoleConstants.aggregateName,
                        transport: .aggregate, inputChannels: 2, outputChannels: 2,
                        nominalSampleRate: 48_000, outputLatencyMs: 0),
        AudioDeviceInfo(uid: "sim.jbl", name: "JBL PartyBox On-The-Go", transport: .bluetooth,
                        inputChannels: 0, outputChannels: 2, nominalSampleRate: 48_000, outputLatencyMs: 220),
        AudioDeviceInfo(uid: "sim.boom", name: "UE BOOM", transport: .bluetooth,
                        inputChannels: 0, outputChannels: 2, nominalSampleRate: 44_100, outputLatencyMs: 180),
        AudioDeviceInfo(uid: "sim.megaboom", name: "UE MEGABOOM", transport: .bluetooth,
                        inputChannels: 0, outputChannels: 2, nominalSampleRate: 48_000, outputLatencyMs: 250),
        AudioDeviceInfo(uid: "sim.mac", name: "Altoparlanti (simulati)", transport: .builtIn,
                        inputChannels: 0, outputChannels: 2, nominalSampleRate: 48_000, outputLatencyMs: 10),
    ]

    /// Default input: 440 Hz sine at 0.3, amplitude-modulated at 2 Hz (0.75...1).
    public static func defaultSignal(frame: Int) -> (Float, Float) {
        let t = Double(frame) / 48_000
        let s = Float(0.3 * (0.75 + 0.25 * sin(2 * Double.pi * 2 * t)) * sin(2 * Double.pi * 440 * t))
        return (s, s)
    }

    /// Invoked on the main queue (`.realtime`) or synchronously (`.manual`).
    public var eventHandler: ((AudioSystemEvent) -> Void)?

    /// Signal fed to input streams, by frame index since the stream started.
    public var inputSignal: (Int) -> (Float, Float) {
        get { lock.withLock { signal } }
        set { lock.withLock { signal = newValue } }
    }

    public let clock: Clock

    private let lock = NSLock()
    // Guarded by `lock`.
    private var signal: (Int) -> (Float, Float) = SimulatedAudioSystem.defaultSignal
    private let order: [String]
    private let originals: [String: AudioDeviceInfo]
    private var infos: [String: AudioDeviceInfo]
    private var present: Set<String>
    private var skews: [String: Double] = [:]
    private var defaultOutput: String?
    /// The devices' own output volume; a missing key means "no settable volume".
    private var hardwareVolumes: [String: Float] = [:]
    private var streams: [Int: Stream] = [:]
    private var nextHandleID = 1
    private var virtualNow = 0.0
    private var recordings: [String: [Float]] = [:]

    private let wallStart = DispatchTime.now().uptimeNanoseconds
    private let tickerCancelled = RTAtomicBool(false)

    public init(clock: Clock, devices: [AudioDeviceInfo] = SimulatedAudioSystem.defaultDevices) {
        self.clock = clock
        order = devices.map(\.uid)
        originals = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        infos = originals
        present = Set(order)
        defaultOutput = devices.first { $0.uid == "sim.mac" }?.uid
            ?? devices.first { $0.outputChannels > 0 && $0.inputChannels == 0 }?.uid
        // Real speakers have their own volume; virtual devices don't.
        hardwareVolumes = Dictionary(uniqueKeysWithValues: devices
            .filter { $0.outputChannels > 0 && $0.transport != .virtual && $0.transport != .aggregate }
            .map { ($0.uid, Float(1)) })
        if clock == .realtime { startTicker() }
    }

    /// The ticker exits on its own at its next tick (it holds the system only weakly
    /// and only for the duration of one tick, so this may run on the ticker thread).
    deinit {
        tickerCancelled.store(true)
    }

    // MARK: - AudioSystem

    public func devices() -> [AudioDeviceInfo] {
        lock.withLock { order.filter(present.contains).compactMap { infos[$0] } }
    }

    public func defaultOutputUID() -> String? {
        lock.withLock { defaultOutput }
    }

    public func setDefaultOutput(uid: String) throws {
        let ok = lock.withLock { () -> Bool in
            guard present.contains(uid), (infos[uid]?.outputChannels ?? 0) > 0 else { return false }
            defaultOutput = uid
            return true
        }
        guard ok else { throw AudioSystemError.deviceNotFound(uid) }
        emit(.defaultOutputChanged(uid: uid))
    }

    public func startInput(uid: String, callback: @escaping InputCallback) throws -> IOHandle {
        try lock.withLock {
            guard present.contains(uid), let info = infos[uid], info.inputChannels > 0 else {
                throw AudioSystemError.deviceNotFound(uid)
            }
            return addStream(uid: uid, kind: .input(callback), channels: info.inputChannels,
                             sampleRate: info.nominalSampleRate)
        }
    }

    public func startOutput(uid: String, callback: @escaping OutputCallback) throws -> IOHandle {
        try lock.withLock {
            guard present.contains(uid), let info = infos[uid], info.outputChannels > 0 else {
                throw AudioSystemError.deviceNotFound(uid)
            }
            return addStream(uid: uid, kind: .output(callback), channels: info.outputChannels,
                             sampleRate: info.nominalSampleRate)
        }
    }

    public func startGenerator(sampleRate: Double, callback: @escaping InputCallback) throws -> IOHandle {
        guard sampleRate.isFinite, sampleRate > 0 else { throw AudioSystemError.deviceNotFound(Self.generatorUID) }
        return lock.withLock {
            addStream(uid: Self.generatorUID, kind: .generator(callback), channels: 2, sampleRate: sampleRate)
        }
    }

    public func stop(_ handle: IOHandle) {
        let stream = lock.withLock { streams.removeValue(forKey: handle.id) }
        stream?.active.store(false)
    }

    // MARK: - Simulation controls

    /// `.manual` only: advances the virtual clock, running due callbacks synchronously.
    public func advance(seconds: Double) {
        precondition(clock == .manual, "advance(seconds:) requires the manual clock")
        guard seconds > 0 else { return }
        let steps = Int((seconds / Self.manualStepSeconds).rounded())
        for _ in 0..<steps {
            let now = lock.withLock { () -> Double in
                virtualNow += Self.manualStepSeconds
                return virtualNow
            }
            tick(now: now)
        }
    }

    /// Multiplies the device's clock rate (e.g. 1.001 = 0.1% fast).
    public func setClockSkew(_ skew: Double, for uid: String) {
        lock.withLock {
            skews[uid] = skew
            reanchorStreams(uid: uid)
        }
    }

    /// `.manual` only: interleaved stereo (first two channels) of everything the
    /// device's output callbacks produced, across all streams on that device.
    public func recordedOutput(uid: String) -> [Float] {
        lock.withLock { recordings[uid] ?? [] }
    }

    /// Silently stops any IO on the device, removes it and emits `deviceDied` then `devicesChanged`.
    public func simulateDisconnect(uid: String) {
        let removed = lock.withLock { () -> [Stream] in
            guard present.remove(uid) != nil else { return [] }
            let dead = streams.values.filter { $0.uid == uid }
            for stream in dead { streams[stream.id] = nil }
            return dead
        }
        removed.forEach { $0.active.store(false) }
        emit(.deviceDied(uid: uid))
        emit(.devicesChanged)
    }

    /// Brings back a disconnected device with its original description, emitting `devicesChanged`.
    public func simulateReconnect(uid: String) {
        let restored = lock.withLock { () -> Bool in
            guard let original = originals[uid], !present.contains(uid) else { return false }
            infos[uid] = original
            present.insert(uid)
            return true
        }
        if restored { emit(.devicesChanged) }
    }

    /// Changes the device's nominal rate (running streams follow it) and emits `sampleRateChanged`.
    public func simulateSampleRate(_ rate: Double, for uid: String) {
        let changed = lock.withLock { () -> Bool in
            guard let info = infos[uid], rate.isFinite, rate > 0 else { return false }
            infos[uid] = AudioDeviceInfo(uid: info.uid, name: info.name, transport: info.transport,
                                         inputChannels: info.inputChannels, outputChannels: info.outputChannels,
                                         nominalSampleRate: rate, outputLatencyMs: info.outputLatencyMs)
            for stream in streams.values where stream.uid == uid { stream.nominalRate = rate }
            reanchorStreams(uid: uid)
            return true
        }
        if changed { emit(.sampleRateChanged(uid: uid, rate: rate)) }
    }

    /// Sets the system default output (nil = none) and emits `defaultOutputChanged`.
    public func simulateDefaultOutput(uid: String?) {
        lock.withLock { defaultOutput = uid }
        emit(.defaultOutputChanged(uid: uid))
    }

    public func hardwareVolume(uid: String) -> Float? {
        lock.withLock { present.contains(uid) ? hardwareVolumes[uid] : nil }
    }

    @discardableResult
    public func setHardwareVolume(uid: String, _ volume: Float) -> Bool {
        lock.withLock {
            guard present.contains(uid), hardwareVolumes[uid] != nil else { return false }
            hardwareVolumes[uid] = volume.isFinite ? min(max(volume, 0), 1) : 0
            return true
        }
    }

    /// Test hook: the device's own volume (nil = the device has none the app can set).
    public func simulateHardwareVolumeSupport(_ volume: Float?, for uid: String) {
        lock.withLock { hardwareVolumes[uid] = volume }
    }

    /// Test hook: the volume changed outside the app (Impostazioni › Suono, speaker buttons).
    public func simulateHardwareVolumeChange(_ volume: Float, for uid: String) {
        lock.withLock { hardwareVolumes[uid] = volume }
        emit(.hardwareVolumeChanged(uid: uid, volume: volume))
    }

    // MARK: - Scheduling

    /// Requires `lock`.
    private func addStream(uid: String, kind: Stream.Kind, channels: Int, sampleRate: Double) -> IOHandle {
        let handle = IOHandle(id: nextHandleID, uid: uid)
        nextHandleID += 1
        let stream = Stream(id: handle.id, uid: uid, kind: kind, channels: channels)
        stream.nominalRate = sampleRate
        stream.rate = sampleRate * (skews[uid] ?? 1)
        stream.anchorTime = currentTime()
        streams[handle.id] = stream
        return handle
    }

    /// Requires `lock`. Restarts rate integration so a rate change does not jump the clock.
    private func reanchorStreams(uid: String) {
        let now = currentTime()
        for stream in streams.values where stream.uid == uid {
            stream.anchorFrames += Int((now - stream.anchorTime) * stream.rate)
            stream.anchorTime = now
            stream.rate = stream.nominalRate * (skews[uid] ?? 1)
        }
    }

    /// Requires `lock`.
    private func currentTime() -> Double {
        switch clock {
        case .manual: return virtualNow
        case .realtime: return Double(DispatchTime.now().uptimeNanoseconds - wallStart) / 1e9
        }
    }

    /// Runs every block due at `now`: inputs/generators first, then outputs.
    /// Callbacks run outside the lock, so they may call back into the system.
    private func tick(now: Double) {
        let (due, signal) = lock.withLock { () -> ([(Stream, Int)], (Int) -> (Float, Float)) in
            var due: [(Stream, Int)] = []
            for stream in streams.values {
                let available = stream.anchorFrames + Int((now - stream.anchorTime) * stream.rate)
                let blocks = (available - stream.scheduledFrames) / Self.blockFrames
                if blocks > 0 {
                    stream.scheduledFrames += blocks * Self.blockFrames
                    due.append((stream, blocks))
                }
            }
            due.sort { ($0.0.isOutput ? 1 : 0, $0.0.id) < ($1.0.isOutput ? 1 : 0, $1.0.id) }
            return (due, self.signal)
        }
        for (stream, blocks) in due {
            for _ in 0..<blocks where stream.active.load() {
                fire(stream, signal: signal)
            }
        }
    }

    private func fire(_ stream: Stream, signal: (Int) -> (Float, Float)) {
        let frames = Self.blockFrames
        let channels = stream.channels
        let buffer = stream.buffer
        buffer.update(repeating: 0, count: frames * channels)
        switch stream.kind {
        case .input(let callback):
            for i in 0..<frames {
                let (l, r) = signal(stream.renderedFrames + i)
                buffer[i * channels] = channels == 1 ? (l + r) * 0.5 : l
                if channels >= 2 { buffer[i * channels + 1] = r }
            }
            callback(UnsafePointer(buffer), frames, channels)
        case .generator(let callback):
            callback(UnsafePointer(buffer), frames, channels)
        case .output(let callback):
            callback(buffer, frames, channels)
            if clock == .manual { record(stream, frames: frames) }
        }
        stream.renderedFrames += frames
    }

    private func record(_ stream: Stream, frames: Int) {
        let channels = stream.channels
        let buffer = stream.buffer
        var stereo = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            stereo[2 * i] = buffer[i * channels]
            stereo[2 * i + 1] = channels >= 2 ? buffer[i * channels + 1] : buffer[i * channels]
        }
        lock.withLock { recordings[stream.uid, default: []].append(contentsOf: stereo) }
    }

    private func startTicker() {
        let cancelled = tickerCancelled
        let thread = Thread { [weak self] in
            while !cancelled.load() {
                Thread.sleep(forTimeInterval: SimulatedAudioSystem.realtimeTickSeconds)
                guard let self else { break }
                let now = self.lock.withLock { self.currentTime() }
                self.tick(now: now)
            }
        }
        thread.name = "MultiSpeakerSync.SimulatedAudioSystem"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    // MARK: - Events

    private func emit(_ event: AudioSystemEvent) {
        if clock == .manual || Thread.isMainThread {
            eventHandler?(event)
        } else {
            DispatchQueue.main.async { [weak self] in self?.eventHandler?(event) }
        }
    }
}

/// One running simulated stream. Scheduling fields are guarded by the system lock;
/// `renderedFrames` and `buffer` belong to the clock thread.
private final class Stream {
    enum Kind {
        case input(InputCallback)
        case generator(InputCallback)
        case output(OutputCallback)
    }

    let id: Int
    let uid: String
    let kind: Kind
    let channels: Int
    let buffer: UnsafeMutablePointer<Float>
    let active = RTAtomicBool(true)

    var nominalRate = 0.0
    var rate = 0.0
    var anchorTime = 0.0
    var anchorFrames = 0
    var scheduledFrames = 0
    var renderedFrames = 0

    var isOutput: Bool {
        if case .output = kind { return true }
        return false
    }

    init(id: Int, uid: String, kind: Kind, channels: Int) {
        self.id = id
        self.uid = uid
        self.kind = kind
        self.channels = channels
        let count = SimulatedAudioSystem.blockFrames * channels
        buffer = .allocate(capacity: count)
        buffer.initialize(repeating: 0, count: count)
    }

    deinit { buffer.deallocate() }
}
