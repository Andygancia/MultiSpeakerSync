import AppKit
import Foundation
import Observation
import MultiSpeakerCore

/// State and actions behind the main window: the speaker list, start/stop, per-speaker
/// delay/volume/mute and the alert queue.
///
/// Threading: main actor only. `start()` is `async`: the virtual output setup and the
/// engine start (which calls `startInput`, and that may block on the microphone permission
/// prompt) run on a detached task, then the model hops back to the main actor to attach
/// pipelines and publish state. Callers in views use `Task { await model.start() }`; tests
/// `await model.start()`, which is deterministic with `SimulatedAudioSystem(clock: .manual)`.
@MainActor @Observable
public final class AppModel {
    /// Linear level span: dBFS -60…0 maps to 0…1.
    static let levelFloorDb: Float = -60
    /// Meter fall rate.
    static let levelDecayDbPerSecond: Float = 20
    static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    public let isSimulated: Bool
    let engine: AudioEngine

    public private(set) var outputs: [OutputRow] = []
    public private(set) var isRunning = false
    /// True while `start()` is waiting for the background engine start.
    public private(set) var isStarting = false
    public private(set) var captureStatus: CaptureStatus = .missingDriver
    public private(set) var systemOutputName: String?
    public private(set) var systemOutputIsVirtual = false
    /// The banner shows the first one; never two alerts with the same `Kind`.
    public private(set) var alerts: [AppAlert] = []

    @ObservationIgnored private let system: AudioSystem
    @ObservationIgnored private let virtualDevice: VirtualDeviceProvider
    @ObservationIgnored private let profileStore: ProfileStore?
    /// UID returned by `ensurePublishedOutput()`; may not be listed in `devices()` yet.
    @ObservationIgnored private var publishedUID: String?
    @ObservationIgnored private var stopRequestedWhileStarting = false
    @ObservationIgnored private var lastLevelRefresh: TimeInterval?

    public init(system: AudioSystem, virtualDevice: VirtualDeviceProvider, profileStore: ProfileStore?,
                isSimulated: Bool) {
        self.system = system
        self.virtualDevice = virtualDevice
        self.profileStore = profileStore
        self.isSimulated = isSimulated
        engine = AudioEngine(system: system)
        system.eventHandler = { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handle(event) }
            } else {
                DispatchQueue.main.async { self?.handle(event) }
            }
        }
        refreshAll()
    }

    public static func live() -> AppModel {
        let system = CoreAudioSystem()
        return AppModel(system: system, virtualDevice: BlackHoleVirtualDevice(system: system),
                        profileStore: nil, isSimulated: false)
    }

    public static func simulated() -> AppModel {
        let system = SimulatedAudioSystem(clock: .realtime)
        return AppModel(system: system, virtualDevice: SimulatedVirtualDevice(system: system),
                        profileStore: nil, isSimulated: true)
    }

    // MARK: - Start / stop

    /// Publishes the virtual output, starts capture, then attaches every selected valid row.
    public func start() async {
        guard !isRunning, !isStarting else { return }
        guard let captureUID = virtualDevice.captureDeviceUID(in: system.devices()) else {
            captureStatus = .missingDriver
            enqueue(.blackHoleMissing())
            return
        }
        isStarting = true
        stopRequestedWhileStarting = false
        let job = StartJob(engine: engine, virtualDevice: virtualDevice, captureUID: captureUID)
        let result = await Task.detached(priority: .userInitiated) { job.run() }.value
        isStarting = false

        switch result {
        case .success(let published):
            publishedUID = published
            if stopRequestedWhileStarting {
                engine.stop()
                return
            }
            isRunning = true
            captureStatus = .ready(rate: engine.inputSampleRate)
            alerts.removeAll { [.blackHoleMissing, .permissionDenied, .engineFailure].contains($0.kind) }
            refreshDevices()
            for row in outputs where row.isSelected { attachPipeline(row.uid) }
            refreshSystemOutput()
        case .failure(let error):
            handleStartError(error)
        }
    }

    public func stop() {
        if isStarting {
            stopRequestedWhileStarting = true
            return
        }
        engine.stop()
        isRunning = false
        for i in outputs.indices {
            outputs[i].level = 0
            if outputs[i].status == .active { outputs[i].status = .available }
        }
    }

    private func handleStartError(_ error: Error) {
        switch error {
        case AudioSystemError.permissionDenied:
            captureStatus = .permissionDenied
            enqueue(.permissionDenied())
        case AudioSystemError.deviceNotFound(BlackHoleConstants.captureUID):
            captureStatus = .missingDriver
            enqueue(.blackHoleMissing())
        default:
            enqueue(.engineFailure(error))
        }
    }

    // MARK: - Per-row controls

    public func setSelected(_ uid: String, _ selected: Bool) {
        guard let i = index(of: uid) else { return }
        outputs[i].isSelected = selected
        if selected {
            if case .unsupported(let issue) = status(forDevice: device(uid)) {
                outputs[i].status = .unsupported(issue)
                enqueue(.unsupportedFormat(uid: uid, name: outputs[i].name, issue: issue))
                return
            }
            if isRunning { attachPipeline(uid) }
        } else {
            idleEngine?.removeOutput(uid: uid)
            outputs[i].level = 0
            if outputs[i].status == .active { outputs[i].status = .available }
        }
    }

    public func setDelay(_ uid: String, ms: Double) {
        guard let i = index(of: uid) else { return }
        let value = DelayMath.clampDelayMs(ms)
        outputs[i].delayMs = value
        idleEngine?.pipeline(for: uid)?.delayMs = value
    }

    public func setVolume(_ uid: String, _ v: Float) {
        guard let i = index(of: uid) else { return }
        let value = v.isNaN ? 0 : min(max(v, 0), 1)
        outputs[i].volume = value
        idleEngine?.pipeline(for: uid)?.volume = value
    }

    public func setMuted(_ uid: String, _ m: Bool) {
        guard let i = index(of: uid) else { return }
        outputs[i].isMuted = m
        idleEngine?.pipeline(for: uid)?.isMuted = m
    }

    /// Creates the row's pipeline with the row's current values. Requires a running engine.
    private func attachPipeline(_ uid: String) {
        guard isRunning, let i = index(of: uid), let info = device(uid),
              FormatValidator.validateOutput(info) == nil else { return }
        do {
            let pipeline = try engine.addOutput(uid: uid, outputSampleRate: info.nominalSampleRate)
            pipeline.delayMs = outputs[i].delayMs
            pipeline.volume = outputs[i].volume
            pipeline.isMuted = outputs[i].isMuted
            outputs[i].status = .active
        } catch {
            outputs[i].status = .available
            enqueue(.engineFailure(error))
        }
    }

    // MARK: - Alerts

    public func perform(_ action: AppAlert.Action, on alert: AppAlert) {
        switch action {
        case .dismiss, .switchToSimulated:
            // Switching mode replaces the whole model: the view forwards it to the App.
            remove(alert)
        case .restoreDefaultOutput:
            do {
                let uid = try publishedUID ?? virtualDevice.ensurePublishedOutput()
                publishedUID = uid
                try system.setDefaultOutput(uid: uid)
                remove(alert)
            } catch {
                enqueue(.engineFailure(error))
            }
            refreshSystemOutput()
        case .openPrivacySettings:
            NSWorkspace.shared.open(Self.privacySettingsURL)
            remove(alert)
        case .openGuide:
            break // The guide arrives in a later task.
        }
    }

    private func enqueue(_ alert: AppAlert) {
        guard !alerts.contains(where: { $0.kind == alert.kind }) else { return }
        alerts.append(alert)
    }

    private func remove(_ alert: AppAlert) {
        alerts.removeAll { $0.id == alert.id }
    }

    // MARK: - Levels

    /// Called by the view at 20 Hz.
    public func refreshLevels() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = Float(min(max(now - (lastLevelRefresh ?? now - 0.05), 0), 0.5))
        lastLevelRefresh = now
        let decay = Self.levelDecayDbPerSecond / -Self.levelFloorDb * dt
        for i in outputs.indices {
            let peak = idleEngine?.pipeline(for: outputs[i].uid)?.readPeak() ?? 0
            let level = max(Self.level(forPeak: peak), outputs[i].level - decay, 0)
            if level != outputs[i].level { outputs[i].level = level }
        }
    }

    /// Linear peak → 0…1 over dBFS -60…0.
    static func level(forPeak peak: Float) -> Float {
        guard peak > 0, peak.isFinite else { return 0 }
        let db = 20 * log10(peak)
        return min(max((db - levelFloorDb) / -levelFloorDb, 0), 1)
    }

    // MARK: - System events

    func handle(_ event: AudioSystemEvent) {
        switch event {
        case .devicesChanged, .sampleRateChanged:
            refreshAll()
        case .defaultOutputChanged:
            refreshSystemOutput()
        case .deviceDied(let uid):
            idleEngine?.removeOutput(uid: uid)
            if let i = index(of: uid) {
                outputs[i].status = .disconnected
                outputs[i].level = 0
            }
        }
    }

    private func refreshAll() {
        refreshDevices()
        refreshSystemOutput()
        if !isRunning, captureStatus != .permissionDenied {
            let devices = system.devices()
            if let uid = virtualDevice.captureDeviceUID(in: devices),
               let info = devices.first(where: { $0.uid == uid }) {
                captureStatus = .ready(rate: info.nominalSampleRate)
            } else {
                captureStatus = .missingDriver
            }
        }
    }

    /// Rebuilds the rows from the current devices, keeping each known row's settings.
    /// Selected rows whose device vanished stay listed as `.disconnected`.
    private func refreshDevices() {
        let devices = system.devices()
        var internalUIDs = virtualDevice.internalUIDs(in: devices)
        if let publishedUID { internalUIDs.insert(publishedUID) }
        let candidates = FormatValidator.outputCandidates(devices, internalUIDs: internalUIDs)
        var rows: [OutputRow] = candidates.map { info in
            var row = outputs.first { $0.uid == info.uid }
                ?? OutputRow(uid: info.uid, name: info.name, transport: info.transport,
                             status: .available, sampleRate: info.nominalSampleRate)
            row.name = info.name
            row.transport = info.transport
            row.sampleRate = info.nominalSampleRate
            row.status = idleEngine?.pipeline(for: info.uid) != nil ? .active : status(forDevice: info)
            return row
        }
        let listed = Set(rows.map(\.uid))
        for var row in outputs where row.isSelected && !listed.contains(row.uid) {
            idleEngine?.removeOutput(uid: row.uid)
            row.status = .disconnected
            row.level = 0
            rows.append(row)
        }
        outputs = rows
        for row in outputs where row.isSelected && row.status == .available && isRunning {
            attachPipeline(row.uid)
        }
    }

    private func refreshSystemOutput() {
        let devices = system.devices()
        guard let uid = system.defaultOutputUID() else {
            systemOutputName = nil
            systemOutputIsVirtual = false
            return
        }
        let isVirtual = uid == publishedUID || uid == virtualDevice.publishedOutputUID(in: devices)
        systemOutputIsVirtual = isVirtual
        systemOutputName = devices.first { $0.uid == uid }?.name ?? (isVirtual ? virtualDevice.displayName : nil)
    }

    // MARK: - Helpers

    /// The engine when no background start owns it; nil while `start()` is in flight.
    private var idleEngine: AudioEngine? { isStarting ? nil : engine }

    private func index(of uid: String) -> Int? {
        outputs.firstIndex { $0.uid == uid }
    }

    private func device(_ uid: String) -> AudioDeviceInfo? {
        system.devices().first { $0.uid == uid }
    }

    private func status(forDevice info: AudioDeviceInfo?) -> ConnectionStatus {
        guard let info else { return .disconnected }
        if let issue = FormatValidator.validateOutput(info) { return .unsupported(issue) }
        return .available
    }
}

/// Runs the blocking part of `start()` off the main actor. The engine is only touched by
/// this job while `AppModel.isStarting` is true, during which the model leaves it alone
/// (no pipeline is attached and `stop()` is deferred to the end of the start).
private final class StartJob: @unchecked Sendable {
    let engine: AudioEngine
    let virtualDevice: VirtualDeviceProvider
    let captureUID: String

    init(engine: AudioEngine, virtualDevice: VirtualDeviceProvider, captureUID: String) {
        self.engine = engine
        self.virtualDevice = virtualDevice
        self.captureUID = captureUID
    }

    func run() -> Result<String, Error> {
        do {
            let published = try virtualDevice.ensurePublishedOutput()
            try engine.start(captureUID: captureUID)
            return .success(published)
        } catch {
            return .failure(error)
        }
    }
}
