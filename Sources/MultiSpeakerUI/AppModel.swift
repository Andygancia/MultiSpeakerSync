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
    /// Meter levels, deliberately outside `outputs` (see `LevelMeters`).
    public let meters = LevelMeters()
    /// Capture level, same 0…1 scale as the output meters.
    public var inputLevel: Float { meters.inputLevel }
    /// True while the periodic click replaces the capture (see `setSyncTest`).
    public private(set) var isSyncTestActive = false
    /// Saved profiles, sorted by name.
    public private(set) var profiles: [Profile] = []
    /// Drives the guide sheet in `ContentView`.
    public var isGuidePresented = false
    /// The profile last applied or saved; cleared when it is deleted.
    public private(set) var currentProfileID: UUID?
    /// Global level applied on top of every speaker's own volume, 0…1.
    public private(set) var masterVolume: Float = 1
    public var currentProfile: Profile? { profiles.first { $0.id == currentProfileID } }
    /// Click period of the sync test, 500…2000 ms.
    public var clickIntervalMs: Double = 1_000 {
        didSet {
            let value = min(max(clickIntervalMs.isFinite ? clickIntervalMs : 1_000, 500), 2_000)
            if value != clickIntervalMs { clickIntervalMs = value; return }
            engine.clickIntervalMs = value
        }
    }

    @ObservationIgnored private let system: AudioSystem
    @ObservationIgnored private let virtualDevice: VirtualDeviceProvider
    @ObservationIgnored private let profileStore: ProfileStore?
    /// Where the master volume is remembered across launches; nil keeps it in memory only.
    @ObservationIgnored private let defaults: UserDefaults?
    static let masterVolumeKey = "masterVolume"
    /// UID returned by `ensurePublishedOutput()`; may not be listed in `devices()` yet.
    @ObservationIgnored private var publishedUID: String?
    @ObservationIgnored private var stopRequestedWhileStarting = false
    /// Whether the engine was already running when the sync test was switched on.
    @ObservationIgnored private var wasRunningBeforeSyncTest = false
    @ObservationIgnored private var restartRequestedWhileStarting = false
    /// Devices that sent `deviceDied`. One still listed by `devices()` stays disconnected
    /// until a listing without it (`seenAbsentUIDs`) proves it went away and came back.
    @ObservationIgnored private var deadUIDs: Set<String> = []
    @ObservationIgnored private var seenAbsentUIDs: Set<String> = []
    /// Devices whose output refused the float32 stream format; not retried until the device
    /// goes away, changes rate, or the user selects it again.
    @ObservationIgnored private var unsupportedStreamUIDs: Set<String> = []
    /// Speakers whose volume was set (slider or profile) while they were absent: the row's
    /// volume is written to the speaker when it is attached, instead of read from it.
    @ObservationIgnored private var pendingVolumeUIDs: Set<String> = []
    /// Capture device of the running engine; nil when stopped or running on the click generator.
    @ObservationIgnored private var runningCaptureUID: String?
    /// Last default output seen, to tell whether a change moved sound away from the published output.
    @ObservationIgnored private var defaultOutputUID: String?
    /// Monotonic clock (seconds) for the level meters' decay.
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private var lastLevelRefresh: TimeInterval?
    /// The engine restart after a capture rate change, if one is in flight (awaited by tests).
    @ObservationIgnored private(set) var pendingRestart: Task<Void, Never>?

    public init(system: AudioSystem, virtualDevice: VirtualDeviceProvider, profileStore: ProfileStore?,
                isSimulated: Bool, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                defaults: UserDefaults? = nil) {
        self.system = system
        self.virtualDevice = virtualDevice
        self.profileStore = profileStore
        self.isSimulated = isSimulated
        self.now = now
        self.defaults = defaults
        engine = AudioEngine(system: system)
        if let stored = (defaults?.object(forKey: Self.masterVolumeKey) as? NSNumber)?.floatValue, stored.isFinite {
            masterVolume = min(max(stored, 0), 1)
        }
        engine.masterVolume = masterVolume
        system.eventHandler = { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handle(event) }
            } else {
                DispatchQueue.main.async { self?.handle(event) }
            }
        }
        defaultOutputUID = system.defaultOutputUID()
        refreshAll()
        loadProfiles()
    }

    public static func live() -> AppModel {
        let system = CoreAudioSystem()
        return AppModel(system: system, virtualDevice: BlackHoleVirtualDevice(system: system),
                        profileStore: ProfileStore(directory: ProfileStore.defaultDirectory()),
                        isSimulated: false, defaults: .standard)
    }

    public static func simulated() -> AppModel {
        let system = SimulatedAudioSystem(clock: .realtime)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MultiSpeakerSync-sim-\(UUID().uuidString)", isDirectory: true)
        return AppModel(system: system, virtualDevice: SimulatedVirtualDevice(system: system),
                        profileStore: ProfileStore(directory: directory), isSimulated: true)
    }

    // MARK: - Start / stop

    /// Publishes the virtual output, starts capture, then attaches every selected valid row.
    /// Pressing Avvia also retries speakers that died or refused the format.
    public func start() async {
        guard !isRunning, !isStarting else { return }
        deadUIDs.removeAll()
        seenAbsentUIDs.removeAll()
        unsupportedStreamUIDs.removeAll()
        await startCapture()
    }

    /// `start()` without the user-initiated retries (used by the automatic restart).
    @discardableResult
    private func startCapture() async -> Bool {
        guard !isRunning, !isStarting else { return false }
        guard let captureUID = virtualDevice.captureDeviceUID(in: system.devices()) else {
            captureStatus = .missingDriver
            enqueue(.blackHoleMissing())
            return false
        }
        return await performStart(captureUID: captureUID)
    }

    /// Starts the engine on `captureUID`, or on the click generator when nil (no virtual
    /// output is published and no BlackHole alert is raised). Returns whether it is running.
    @discardableResult
    private func performStart(captureUID: String?) async -> Bool {
        isStarting = true
        stopRequestedWhileStarting = false
        let job = StartJob(engine: engine, virtualDevice: virtualDevice, captureUID: captureUID)
        let result = await Task.detached(priority: .userInitiated) { job.run() }.value
        isStarting = false

        switch result {
        case .success(let published):
            if let published { publishedUID = published }
            if stopRequestedWhileStarting {
                engine.stop()
                resetSyncTest()
                return false
            }
            engine.masterVolume = masterVolume // may have changed while the start was in flight
            isRunning = true
            runningCaptureUID = captureUID
            if captureUID != nil {
                captureStatus = .ready(rate: engine.inputSampleRate)
                alerts.removeAll { [.blackHoleMissing, .permissionDenied, .engineFailure].contains($0.kind) }
            }
            refreshDevices()
            for row in outputs where row.isSelected { attachPipeline(row.uid) }
            refreshSystemOutput()
            if restartRequestedWhileStarting {
                restartRequestedWhileStarting = false
                restartEngine()
            }
            return true
        case .failure(let error):
            handleStartError(error)
            return false
        }
    }

    public func stop() {
        if isStarting {
            stopRequestedWhileStarting = true
            restartRequestedWhileStarting = false
            return
        }
        resetSyncTest()
        stopEngine()
    }

    private func stopEngine() {
        engine.stop()
        isRunning = false
        runningCaptureUID = nil
        meters.resetAll()
        for i in outputs.indices {
            if outputs[i].status == .active { outputs[i].status = .available }
        }
    }

    // MARK: - Sync test

    /// Switches the periodic click on or off. Starting from a stopped engine uses the
    /// normal start when BlackHole is present, else the click generator (no alert).
    public func setSyncTest(_ on: Bool) async {
        guard !isStarting, on != isSyncTestActive else { return }
        if on {
            wasRunningBeforeSyncTest = isRunning
            engine.source = .testClick
            isSyncTestActive = true
            if !isRunning {
                let captureUID = virtualDevice.captureDeviceUID(in: system.devices())
                let started = await performStart(captureUID: captureUID)
                if !started {
                    resetSyncTest()
                }
            }
        } else {
            let startedForTest = !wasRunningBeforeSyncTest
            resetSyncTest()
            if startedForTest, isRunning { stop() }
        }
    }

    private func resetSyncTest() {
        engine.source = .capture
        isSyncTestActive = false
    }

    /// Sets each active selected speaker's delay so the slowest declared latency lines up.
    public func applySuggestedDelays() {
        let devices = system.devices()
        var latencies: [String: Double] = [:]
        for row in outputs where row.isSelected && row.status == .active {
            if let info = devices.first(where: { $0.uid == row.uid }) {
                latencies[row.uid] = info.outputLatencyMs
            }
        }
        for (uid, ms) in DelayMath.suggestedDelays(latenciesMs: latencies) {
            setDelay(uid, ms: ms)
        }
    }

    public func nudgeDelay(_ uid: String, by deltaMs: Double) {
        guard let i = index(of: uid) else { return }
        setDelay(uid, ms: outputs[i].delayMs + deltaMs)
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
            // An explicit selection retries a speaker that died or refused the format.
            deadUIDs.remove(uid)
            seenAbsentUIDs.remove(uid)
            unsupportedStreamUIDs.remove(uid)
            let deviceStatus = status(forDevice: device(uid))
            if case .unsupported(let issue) = deviceStatus {
                outputs[i].status = .unsupported(issue)
                enqueueReplacingDeviceAlerts(.unsupportedFormat(uid: uid, name: outputs[i].name, issue: issue), uid: uid)
                return
            }
            if outputs[i].status != .active { outputs[i].status = deviceStatus }
            if isRunning { attachPipeline(uid) }
        } else {
            idleEngine?.removeOutput(uid: uid)
            meters.reset(uid)
            if outputs[i].status == .active { outputs[i].status = .available }
        }
    }

    public func setDelay(_ uid: String, ms: Double) {
        guard let i = index(of: uid) else { return }
        let value = DelayMath.clampDelayMs(ms)
        outputs[i].delayMs = value
        idleEngine?.pipeline(for: uid)?.delayMs = value
    }

    /// Sets the speaker's own volume when it has one (the signal then stays at full level,
    /// which avoids a quiet, hissy speaker); otherwise lowers the signal sent to it.
    public func setVolume(_ uid: String, _ v: Float) {
        guard let i = index(of: uid) else { return }
        let value = v.isNaN ? 0 : min(max(v, 0), 1)
        outputs[i].volume = value
        guard device(uid) != nil else {
            pendingVolumeUIDs.insert(uid)
            return
        }
        pendingVolumeUIDs.remove(uid)
        let onSpeaker = system.setHardwareVolume(uid: uid, value)
        idleEngine?.pipeline(for: uid)?.volume = onSpeaker ? 1 : value
    }

    /// Sets the global level: forwarded to every pipeline (present and future) and remembered.
    /// Speakers' own volumes, hardware included, are left alone.
    public func setMasterVolume(_ v: Float) {
        let value = v.isNaN ? 0 : min(max(v, 0), 1)
        masterVolume = value
        idleEngine?.masterVolume = value
        defaults?.set(value, forKey: Self.masterVolumeKey)
    }

    public func setMuted(_ uid: String, _ m: Bool) {
        guard let i = index(of: uid) else { return }
        outputs[i].isMuted = m
        idleEngine?.pipeline(for: uid)?.isMuted = m
    }

    /// Creates the row's pipeline with the row's current values. Requires a running engine.
    private func attachPipeline(_ uid: String) {
        guard isRunning, !deadUIDs.contains(uid), !unsupportedStreamUIDs.contains(uid),
              let i = index(of: uid), let info = device(uid),
              FormatValidator.validateOutput(info) == nil else { return }
        do {
            let pipeline = try engine.addOutput(uid: uid, outputSampleRate: info.nominalSampleRate)
            pipeline.delayMs = outputs[i].delayMs
            if pendingVolumeUIDs.remove(uid) != nil, system.setHardwareVolume(uid: uid, outputs[i].volume) {
                // Set while the speaker was away: it gets the app's value now.
                pipeline.volume = 1
            } else if let speakerVolume = system.hardwareVolume(uid: uid) {
                // The speaker's volume may have changed while nothing listened to it.
                outputs[i].volume = speakerVolume
                pipeline.volume = 1
            } else {
                pipeline.volume = outputs[i].volume
            }
            pipeline.isMuted = outputs[i].isMuted
            outputs[i].status = .active
        } catch let error as AudioSystemError where error.isUnsupportedFormat {
            unsupportedStreamUIDs.insert(uid)
            outputs[i].status = .unsupported(.unsupportedStreamFormat)
            enqueueReplacingDeviceAlerts(.unsupportedFormat(uid: uid, name: outputs[i].name,
                                                            issue: .unsupportedStreamFormat), uid: uid)
        } catch EngineError.tooManyOutputs {
            outputs[i].isSelected = false
            outputs[i].status = .available
            enqueue(.tooManyOutputs())
        } catch {
            outputs[i].status = .available
            enqueue(.engineFailure(error, whileRunning: true))
        }
    }

    // MARK: - Profiles

    /// Loads the store, then applies the last used profile if it still exists.
    private func loadProfiles() {
        guard let store = profileStore else { return }
        do {
            try store.load()
        } catch ProfileStoreError.corruptedFileBackedUp(let backup) {
            enqueue(.profileFileCorrupted(backup: backup))
        } catch {
            enqueue(.profileError(error))
        }
        profiles = store.profiles
        if let id = store.lastUsedProfileID, profiles.contains(where: { $0.id == id }) {
            applyProfile(id: id)
        }
    }

    /// Saves the selected rows (including disconnected ones) under `name`, replacing a
    /// profile with the same name, and makes it the current one.
    public func saveProfile(named name: String) throws {
        guard let store = profileStore else { return }
        let settings = outputs.filter(\.isSelected).map {
            OutputSettings(deviceUID: $0.uid, deviceName: $0.name, delayMs: $0.delayMs,
                           volume: $0.volume, isMuted: $0.isMuted)
        }
        let profile = try store.upsert(name: name, outputs: settings, masterVolume: masterVolume)
        profiles = store.profiles
        currentProfileID = profile.id
        try? store.markUsed(id: profile.id) // the profile is saved; remembering it is best effort
    }

    /// True when `name` (trimmed, case-insensitive) belongs to a saved profile other than the
    /// current one: saving would replace it, so the sheet asks for confirmation.
    public func profileNameConflicts(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return profiles.contains {
            $0.id != currentProfileID && $0.name.compare(trimmed, options: [.caseInsensitive]) == .orderedSame
        }
    }

    /// Deselects every speaker, then selects the profile's ones with their settings. A saved
    /// speaker that is not present becomes a `.disconnected` row that attaches when it returns.
    public func applyProfile(id: UUID) {
        guard let store = profileStore, let profile = profiles.first(where: { $0.id == id }) else { return }
        if let master = profile.masterVolume { setMasterVolume(master) }
        for row in outputs where row.isSelected { setSelected(row.uid, false) }
        refreshDevices() // drops unselected rows of speakers that are gone
        for settings in profile.outputs {
            if index(of: settings.deviceUID) == nil {
                outputs.append(OutputRow(uid: settings.deviceUID, name: settings.deviceName, transport: .other,
                                         status: .disconnected, sampleRate: 0))
            }
            setDelay(settings.deviceUID, ms: settings.delayMs)
            setVolume(settings.deviceUID, settings.volume)
            setMuted(settings.deviceUID, settings.isMuted)
            setSelected(settings.deviceUID, true)
        }
        currentProfileID = id
        do { try store.markUsed(id: id) } catch { enqueue(.profileError(error)) }
    }

    public func deleteProfile(id: UUID) {
        guard let store = profileStore else { return }
        do { try store.delete(id: id) } catch { enqueue(.profileError(error)) }
        profiles = store.profiles
        if currentProfileID == id { currentProfileID = nil }
    }

    // MARK: - Alerts

    public func perform(_ action: AppAlert.Action, on alert: AppAlert) {
        switch action {
        case .dismiss, .switchToSimulated:
            // Switching mode replaces the whole model: the view forwards it to the App.
            remove(alert)
        case .restoreDefaultOutput:
            // Never creates the published output here: that may block, and belongs to `start()`.
            guard !isStarting else { return }
            let uid = virtualOutputUID
            guard device(uid) != nil else { return }
            do {
                try system.setDefaultOutput(uid: uid)
                remove(alert)
            } catch {
                enqueue(.engineFailure(error, whileRunning: isRunning))
            }
            refreshSystemOutput()
        case .openPrivacySettings:
            NSWorkspace.shared.open(Self.privacySettingsURL)
            remove(alert)
        case .openGuide:
            isGuidePresented = true
        }
    }

    private func enqueue(_ alert: AppAlert) {
        guard !alerts.contains(where: { $0.kind == alert.kind }) else { return }
        alerts.append(alert)
    }

    /// Queues a device-state alert after dropping a stale `deviceReconnected` for the same
    /// device, so the banner never says "di nuovo collegata" for a device that is not.
    private func enqueueReplacingDeviceAlerts(_ alert: AppAlert, uid: String) {
        alerts.removeAll { $0.kind == .deviceReconnected(uid: uid) }
        enqueue(alert)
    }

    private func remove(_ alert: AppAlert) {
        alerts.removeAll { $0.id == alert.id }
    }

    // MARK: - Levels

    /// Called by the view at 20 Hz. Reads (and resets) every pipeline's peak and the
    /// capture peak, maps them to 0…1 and lets each meter fall at most 20 dB/s.
    public func refreshLevels() {
        let time = now()
        let elapsed = max(time - (lastLevelRefresh ?? time), 0)
        lastLevelRefresh = time
        let engine = idleEngine
        for i in outputs.indices {
            let peak = engine?.pipeline(for: outputs[i].uid)?.readPeak() ?? 0
            // A muted speaker plays silence: ignore the fade-out block still in the peak.
            let target = outputs[i].isMuted ? 0 : Self.level(forPeak: peak)
            let uid = outputs[i].uid
            meters.setLevel(Self.decayedLevel(previous: meters.level(for: uid), target: target, elapsed: elapsed),
                            for: uid)
        }
        let inputPeak = isRunning ? engine?.readInputPeak() ?? 0 : 0
        meters.setInputLevel(Self.decayedLevel(previous: meters.inputLevel,
                                               target: Self.level(forPeak: inputPeak), elapsed: elapsed))
    }

    /// Linear peak → 0…1: dBFS = 20·log10(max(peak, 1e-6)), level = (dBFS + 60) / 60 clamped.
    static func level(forPeak peak: Float) -> Float {
        guard peak.isFinite else { return 0 }
        let db = 20 * log10(max(peak, 1e-6))
        return min(max((db - levelFloorDb) / -levelFloorDb, 0), 1)
    }

    /// Rises to `target` at once; falls at `levelDecayDbPerSecond` over the 60 dB span.
    static func decayedLevel(previous: Float, target: Float, elapsed: TimeInterval) -> Float {
        let fall = levelDecayDbPerSecond * Float(elapsed) / -levelFloorDb
        return min(max(target, previous - fall, 0), 1)
    }

    // MARK: - System events

    func handle(_ event: AudioSystemEvent) {
        switch event {
        case .devicesChanged:
            refreshAll()
        case .sampleRateChanged(let uid, _):
            handleSampleRateChange(uid)
        case .hardwareVolumeChanged(let uid, let volume):
            // Changed in Impostazioni › Suono or on the speaker: the slider follows,
            // nothing is written back.
            guard let i = index(of: uid), volume.isFinite else { return }
            outputs[i].volume = min(max(volume, 0), 1)
        case .defaultOutputChanged(let uid):
            let previous = defaultOutputUID
            defaultOutputUID = uid
            refreshSystemOutput()
            if uid == virtualOutputUID {
                alerts.removeAll { $0.kind == .defaultOutputChanged }
            }
            if isRunning, let publishedUID, previous == publishedUID, uid != publishedUID {
                let name = uid.flatMap { device($0)?.name } ?? "nessuna uscita"
                enqueue(.defaultOutputChanged(newName: name))
            }
        case .deviceDied(let uid):
            if isRunning, uid == runningCaptureUID {
                captureLost()
                return
            }
            idleEngine?.removeOutput(uid: uid)
            deadUIDs.insert(uid)
            seenAbsentUIDs.remove(uid)
            guard let i = index(of: uid) else { return }
            outputs[i].status = .disconnected
            meters.reset(uid)
            if outputs[i].isSelected {
                enqueueReplacingDeviceAlerts(.deviceDisconnected(uid: uid, name: outputs[i].name), uid: uid)
            }
        }
    }

    private func handleSampleRateChange(_ uid: String) {
        if uid == virtualDevice.captureDeviceUID(in: system.devices()) {
            if isStarting {
                restartRequestedWhileStarting = true
            } else if isRunning {
                // Running on the click generator: the capture device is not in use.
                if uid == runningCaptureUID { restartEngine() }
            } else {
                refreshAll()
            }
            return
        }
        guard !deadUIDs.contains(uid) else { return }
        unsupportedStreamUIDs.remove(uid) // a new rate may come with a usable format
        guard let i = index(of: uid), let info = device(uid) else {
            refreshAll()
            return
        }
        outputs[i].sampleRate = info.nominalSampleRate
        if let issue = FormatValidator.validateOutput(info) {
            idleEngine?.removeOutput(uid: uid)
            meters.reset(uid)
            outputs[i].status = .unsupported(issue)
            if outputs[i].isSelected {
                enqueueReplacingDeviceAlerts(.unsupportedFormat(uid: uid, name: outputs[i].name, issue: issue),
                                             uid: uid)
            }
            return
        }
        alerts.removeAll { $0.kind == .unsupportedFormat(uid: uid) }
        // Re-create at the new rate (or attach a row that was unsupported) with the row's settings.
        if let engine = idleEngine, engine.pipeline(for: uid) != nil {
            engine.removeOutput(uid: uid)
        }
        outputs[i].status = .available
        if outputs[i].isSelected { attachPipeline(uid) }
    }

    /// Stop + start, so every pipeline is re-created at the capture device's new rate.
    /// A sync test keeps running across a successful restart and is reset by a failed one.
    private func restartEngine() {
        stopEngine()
        pendingRestart = Task { [weak self] in
            guard let self else { return }
            if await !self.startCapture(), !self.isRunning, !self.isStarting {
                self.resetSyncTest()
            }
        }
    }

    /// The capture device (BlackHole) died or left the list while running: stop everything
    /// and report it. Its return only updates `captureStatus`; the user presses Avvia.
    private func captureLost() {
        resetSyncTest()
        stopEngine()
        captureStatus = .missingDriver
        enqueue(.blackHoleMissing())
    }

    private func refreshAll() {
        if isRunning, let capture = runningCaptureUID, !system.devices().contains(where: { $0.uid == capture }) {
            captureLost()
        }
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
    /// Selected rows whose device vanished stay listed as `.disconnected`; when such a
    /// device comes back its pipeline is re-created with the row's settings.
    private func refreshDevices() {
        let devices = system.devices()
        var internalUIDs = virtualDevice.internalUIDs(in: devices)
        if let publishedUID { internalUIDs.insert(publishedUID) }
        let candidates = FormatValidator.outputCandidates(devices, internalUIDs: internalUIDs)
        let present = Set(devices.map(\.uid))
        unsupportedStreamUIDs.formIntersection(present)
        for uid in deadUIDs {
            if !present.contains(uid) {
                seenAbsentUIDs.insert(uid)
            } else if seenAbsentUIDs.contains(uid) {
                // Gone and back: a new device instance.
                deadUIDs.remove(uid)
                seenAbsentUIDs.remove(uid)
            }
        }
        var returned: [String] = []
        var rows: [OutputRow] = candidates.map { info in
            let previous = outputs.first { $0.uid == info.uid }
            var row = previous
                ?? OutputRow(uid: info.uid, name: info.name, transport: info.transport,
                             status: .available, volume: system.hardwareVolume(uid: info.uid) ?? 1,
                             sampleRate: info.nominalSampleRate)
            row.name = info.name
            row.transport = info.transport
            row.sampleRate = info.nominalSampleRate
            if deadUIDs.contains(info.uid) {
                row.status = .disconnected
                meters.reset(info.uid)
                return row
            }
            row.status = idleEngine?.pipeline(for: info.uid) != nil ? .active : status(forDevice: info)
            if row.isSelected, previous?.status == .disconnected { returned.append(info.uid) }
            return row
        }
        let listed = Set(rows.map(\.uid))
        for var row in outputs where row.isSelected && !listed.contains(row.uid) {
            idleEngine?.removeOutput(uid: row.uid)
            if row.status == .active {
                // Vanished without a `deviceDied` first.
                enqueueReplacingDeviceAlerts(.deviceDisconnected(uid: row.uid, name: row.name), uid: row.uid)
            }
            row.status = .disconnected
            meters.reset(row.uid)
            rows.append(row)
        }
        outputs = rows
        for row in outputs where row.isSelected && row.status == .available && isRunning {
            attachPipeline(row.uid)
        }
        for uid in returned {
            alerts.removeAll { $0.kind == .deviceDisconnected(uid: uid) }
            guard let row = outputs.first(where: { $0.uid == uid }) else { continue }
            switch row.status {
            case .active:
                enqueue(.deviceReconnected(uid: uid, name: row.name))
            case .unsupported(let issue):
                enqueueReplacingDeviceAlerts(.unsupportedFormat(uid: uid, name: row.name, issue: issue), uid: uid)
            default:
                break
            }
        }
    }

    private func refreshSystemOutput() {
        let devices = system.devices()
        guard let uid = system.defaultOutputUID() else {
            systemOutputName = nil
            systemOutputIsVirtual = false
            return
        }
        let isVirtual = uid == virtualOutputUID
        systemOutputIsVirtual = isVirtual
        systemOutputName = devices.first { $0.uid == uid }?.name ?? (isVirtual ? virtualDevice.displayName : nil)
    }

    // MARK: - Helpers

    /// The published output, or its well-known UID before the first start.
    private var virtualOutputUID: String { publishedUID ?? BlackHoleConstants.aggregateUID }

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
        if unsupportedStreamUIDs.contains(info.uid) { return .unsupported(.unsupportedStreamFormat) }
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
    let captureUID: String?

    init(engine: AudioEngine, virtualDevice: VirtualDeviceProvider, captureUID: String?) {
        self.engine = engine
        self.virtualDevice = virtualDevice
        self.captureUID = captureUID
    }

    func run() -> Result<String?, Error> {
        do {
            let published = captureUID == nil ? nil : try virtualDevice.ensurePublishedOutput()
            try engine.start(captureUID: captureUID)
            return .success(published)
        } catch {
            return .failure(error)
        }
    }
}
