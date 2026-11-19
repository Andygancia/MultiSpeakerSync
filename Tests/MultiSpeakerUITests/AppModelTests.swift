import CoreAudio
import XCTest
@testable import MultiSpeakerCore
@testable import MultiSpeakerUI

/// `AudioSystem` that forwards to a simulated system, failing `startInput` while
/// `inputError` is set and `startOutput` for the UIDs in `outputErrors`.
private final class StubAudioSystem: AudioSystem {
    let base: SimulatedAudioSystem
    var inputError: Error?
    var outputErrors: [String: Error] = [:]
    init(devices: [AudioDeviceInfo] = SimulatedAudioSystem.defaultDevices, inputError: Error? = nil) {
        base = SimulatedAudioSystem(clock: .manual, devices: devices)
        self.inputError = inputError
    }
    var eventHandler: ((AudioSystemEvent) -> Void)? {
        get { base.eventHandler }
        set { base.eventHandler = newValue }
    }
    func devices() -> [AudioDeviceInfo] { base.devices() }
    func defaultOutputUID() -> String? { base.defaultOutputUID() }
    func setDefaultOutput(uid: String) throws { try base.setDefaultOutput(uid: uid) }
    func startInput(uid: String, callback: @escaping InputCallback) throws -> IOHandle {
        if let inputError { throw inputError }
        return try base.startInput(uid: uid, callback: callback)
    }
    func startOutput(uid: String, callback: @escaping OutputCallback) throws -> IOHandle {
        if let error = outputErrors[uid] { throw error }
        return try base.startOutput(uid: uid, callback: callback)
    }
    func startGenerator(sampleRate: Double, callback: @escaping InputCallback) throws -> IOHandle {
        try base.startGenerator(sampleRate: sampleRate, callback: callback)
    }
    func stop(_ handle: IOHandle) { base.stop(handle) }
    func hardwareVolume(uid: String) -> Float? { base.hardwareVolume(uid: uid) }
    func setHardwareVolume(uid: String, _ volume: Float) -> Bool { base.setHardwareVolume(uid: uid, volume) }
}

/// Monotonic test clock for `AppModel.refreshLevels()`.
private final class TestClock {
    var now: TimeInterval = 1_000
}

@MainActor
final class AppModelTests: XCTestCase {
    private let clock = TestClock()

    private func makeModel(devices: [AudioDeviceInfo] = SimulatedAudioSystem.defaultDevices)
        -> (AppModel, SimulatedAudioSystem) {
        let sim = SimulatedAudioSystem(clock: .manual, devices: devices)
        let clock = self.clock
        let model = AppModel(system: sim, virtualDevice: SimulatedVirtualDevice(system: sim),
                             profileStore: nil, isSimulated: true, now: { clock.now })
        return (model, sim)
    }

    /// Advances the simulated audio and the level clock together.
    private func advance(_ sim: SimulatedAudioSystem, seconds: Double) {
        sim.advance(seconds: seconds)
        clock.now += seconds
    }

    /// What the speaker actually plays at: the app's digital gain times the speaker's own volume.
    private func effectiveVolume(_ model: AppModel, _ sim: SimulatedAudioSystem, _ uid: String) throws -> Float {
        try XCTUnwrap(model.engine.pipeline(for: uid)).volume * (sim.hardwareVolume(uid: uid) ?? 1)
    }

    private func row(_ model: AppModel, _ uid: String) throws -> OutputRow {
        try XCTUnwrap(model.outputs.first { $0.uid == uid })
    }

    private func peak(_ samples: some Collection<Float>) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    func testVirtualDevicesNotListed() {
        let (model, _) = makeModel()
        let uids = model.outputs.map(\.uid)
        XCTAssertFalse(uids.contains(BlackHoleConstants.captureUID))
        XCTAssertFalse(uids.contains(BlackHoleConstants.aggregateUID))
        XCTAssertEqual(Set(uids), ["sim.jbl", "sim.boom", "sim.megaboom", "sim.mac"])
        for row in model.outputs {
            XCTAssertEqual(row.delayMs, 0)
            XCTAssertEqual(row.volume, 1)
            XCTAssertFalse(row.isMuted)
            XCTAssertFalse(row.isSelected)
        }
    }

    func testSelectingWhileRunningCreatesPipeline() async throws {
        let (model, sim) = makeModel()
        await model.start()
        XCTAssertTrue(model.isRunning)
        model.setSelected("sim.jbl", true)
        sim.advance(seconds: 1)
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
        XCTAssertGreaterThan(peak(sim.recordedOutput(uid: "sim.jbl")), 0.2)
    }

    func testTwoOutputsReceiveSameAudio() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.megaboom", true)
        await model.start()
        sim.advance(seconds: 1)
        let jbl = Array(sim.recordedOutput(uid: "sim.jbl").suffix(9_600))
        let mega = Array(sim.recordedOutput(uid: "sim.megaboom").suffix(9_600))
        XCTAssertEqual(jbl.count, 9_600)
        XCTAssertEqual(mega.count, 9_600)
        XCTAssertGreaterThan(peak(jbl), 0.1)
        for i in 0..<jbl.count {
            XCTAssertEqual(jbl[i], mega[i], accuracy: 1e-3, "sample \(i)")
        }
    }

    func testSetDelayClampsAndForwards() async throws {
        let (model, _) = makeModel()
        await model.start()
        model.setSelected("sim.jbl", true)
        model.setDelay("sim.jbl", ms: 2_500)
        XCTAssertEqual(try row(model, "sim.jbl").delayMs, 2_000)
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.jbl")).delayMs, 2_000, accuracy: 0.001)
        model.setDelay("sim.jbl", ms: 333.3)
        XCTAssertEqual(try row(model, "sim.jbl").delayMs, 333.3)
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.jbl")).delayMs, 333.3, accuracy: 0.001)
    }

    func testRowValuesAppliedWhenPipelineCreated() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setDelay("sim.jbl", ms: 120)
        model.setVolume("sim.jbl", 0.5)
        model.setMuted("sim.jbl", true)
        await model.start()
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(pipeline.delayMs, 120, accuracy: 0.001)
        XCTAssertEqual(try effectiveVolume(model, sim, "sim.jbl"), 0.5, accuracy: 1e-6)
        XCTAssertTrue(pipeline.isMuted)
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
    }

    func testVolumeAndMuteForwarded() async throws {
        let (model, sim) = makeModel()
        await model.start()
        model.setSelected("sim.jbl", true)
        model.setVolume("sim.jbl", 0.25)
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(try effectiveVolume(model, sim, "sim.jbl"), 0.25, accuracy: 1e-6)
        model.setMuted("sim.jbl", true)
        XCTAssertTrue(pipeline.isMuted)
        XCTAssertEqual(try row(model, "sim.jbl").volume, 0.25)
        XCTAssertTrue(try row(model, "sim.jbl").isMuted)
    }

    func testDeselectAndStopRemovePipelines() async throws {
        let (model, _) = makeModel()
        await model.start()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.mac", true)
        model.setSelected("sim.jbl", false)
        XCTAssertNil(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(try row(model, "sim.jbl").status, .available)
        model.stop()
        XCTAssertFalse(model.isRunning)
        XCTAssertNil(model.engine.pipeline(for: "sim.mac"))
        XCTAssertEqual(try row(model, "sim.mac").status, .available)
        XCTAssertTrue(try row(model, "sim.mac").isSelected)
    }

    func testSelectingUnsupportedRowRaisesAlert() async throws {
        var devices = SimulatedAudioSystem.defaultDevices
        devices.append(AudioDeviceInfo(uid: "sim.hfp", name: "Cuffie", transport: .bluetooth,
                                       inputChannels: 1, outputChannels: 1, nominalSampleRate: 16_000,
                                       outputLatencyMs: 0))
        let (model, _) = makeModel(devices: devices)
        await model.start()
        model.setSelected("sim.hfp", true)
        XCTAssertEqual(try row(model, "sim.hfp").status, .unsupported(.handsFreeMode(rate: 16_000)))
        XCTAssertNil(model.engine.pipeline(for: "sim.hfp"))
        let alert = try XCTUnwrap(model.alerts.first)
        XCTAssertEqual(alert.kind, .unsupportedFormat(uid: "sim.hfp"))
        XCTAssertEqual(alert.title, "«Cuffie» non supporta il formato richiesto")
        XCTAssertTrue(alert.message.hasPrefix("La cassa lavora a 16000 Hz"))
    }

    func testStartWithoutBlackHoleRaisesAlert() async {
        let devices = SimulatedAudioSystem.defaultDevices.filter {
            $0.uid != BlackHoleConstants.captureUID && $0.uid != BlackHoleConstants.aggregateUID
        }
        let (model, _) = makeModel(devices: devices)
        await model.start()
        XCTAssertEqual(model.captureStatus, .missingDriver)
        XCTAssertEqual(model.alerts.first?.title, "BlackHole non è installato")
        XCTAssertEqual(model.alerts.first?.actions, [.openGuide, .switchToSimulated])
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.isGuidePresented)
        model.perform(.openGuide, on: model.alerts[0])
        XCTAssertTrue(model.isGuidePresented)
    }

    private func makeModel(stub: StubAudioSystem, store: ProfileStore? = nil) -> AppModel {
        AppModel(system: stub, virtualDevice: SimulatedVirtualDevice(system: stub.base),
                 profileStore: store, isSimulated: true)
    }

    func testPermissionDeniedRaisesAlert() async {
        let model = makeModel(stub: StubAudioSystem(inputError: AudioSystemError.permissionDenied))
        await model.start()
        XCTAssertEqual(model.alerts.first?.kind, .permissionDenied)
        XCTAssertEqual(model.alerts.first?.title, "Accesso all'audio negato")
        XCTAssertEqual(model.captureStatus, .permissionDenied)
        XCTAssertFalse(model.isRunning)
    }

    func testOtherErrorsRaiseEngineFailure() async {
        let model = makeModel(stub: StubAudioSystem(inputError: AudioSystemError.osStatus(-1, "boom")))
        await model.start()
        XCTAssertEqual(model.alerts.first?.kind, .engineFailure)
        XCTAssertEqual(model.alerts.first?.title, "Impossibile avviare l'audio")
        XCTAssertEqual(model.alerts.first?.message, "Errore CoreAudio -1 durante boom.")
        XCTAssertFalse(model.alerts.first?.message.contains("error 1") ?? true)
        XCTAssertFalse(model.isRunning)
    }

    // MARK: - Error reporting

    /// Default devices plus `count` extra stereo outputs `sim.extra<N>`.
    private func devicesWithExtraOutputs(_ count: Int) -> [AudioDeviceInfo] {
        SimulatedAudioSystem.defaultDevices + (1...count).map {
            AudioDeviceInfo(uid: "sim.extra\($0)", name: "Extra \($0)", transport: .usb, inputChannels: 0,
                            outputChannels: 2, nominalSampleRate: 48_000, outputLatencyMs: 0)
        }
    }

    func testTooManyOutputsRaisesAlertAndDeselects() async throws {
        let (model, _) = makeModel(devices: devicesWithExtraOutputs(5))
        await model.start()
        let uids = model.outputs.map(\.uid)
        XCTAssertEqual(uids.count, 9)
        for uid in uids.prefix(8) { model.setSelected(uid, true) }
        XCTAssertTrue(model.alerts.isEmpty)
        let ninth = uids[8]
        model.setSelected(ninth, true)
        let alert = try XCTUnwrap(model.alerts.first)
        XCTAssertEqual(alert.kind, .tooManyOutputs)
        XCTAssertEqual(alert.title, "Troppe casse selezionate")
        XCTAssertEqual(alert.message, "Puoi usare al massimo 8 casse contemporaneamente.")
        XCTAssertFalse(try row(model, ninth).isSelected)
        XCTAssertEqual(try row(model, ninth).status, .available)
        XCTAssertNil(model.engine.pipeline(for: ninth))
        XCTAssertEqual(model.outputs.filter { $0.status == .active }.count, 8)
    }

    func testUnsupportedStreamFormatMarksRowUnsupported() async throws {
        let stub = StubAudioSystem()
        stub.outputErrors["sim.jbl"] = AudioSystemError.unsupportedStreamFormat("lpcm 16 bit")
        stub.outputErrors["sim.boom"] = AudioSystemError.osStatus(Int32(kAudioDeviceUnsupportedFormatError), "start device")
        let model = makeModel(stub: stub)
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        model.setSelected("sim.mac", true)
        await model.start()
        XCTAssertTrue(model.isRunning)
        for uid in ["sim.jbl", "sim.boom"] {
            XCTAssertEqual(try row(model, uid).status, .unsupported(.unsupportedStreamFormat))
            XCTAssertNil(model.engine.pipeline(for: uid))
            let alert = try XCTUnwrap(model.alerts.first { $0.kind == .unsupportedFormat(uid: uid) })
            XCTAssertEqual(alert.message, "Il dispositivo non usa un formato PCM float compatibile.")
        }
        XCTAssertFalse(model.alerts.contains { $0.kind == .engineFailure })
        XCTAssertEqual(try row(model, "sim.mac").status, .active)
        // A later device list refresh does not retry it or flip it back to available.
        stub.base.eventHandler?(.devicesChanged)
        XCTAssertEqual(try row(model, "sim.jbl").status, .unsupported(.unsupportedStreamFormat))
    }

    func testAttachFailureWhileRunningUsesRunningTitle() async throws {
        let stub = StubAudioSystem()
        stub.outputErrors["sim.jbl"] = AudioSystemError.osStatus(-50, "start device")
        let model = makeModel(stub: stub)
        await model.start()
        model.setSelected("sim.jbl", true)
        let alert = try XCTUnwrap(model.alerts.first)
        XCTAssertEqual(alert.kind, .engineFailure)
        XCTAssertEqual(alert.title, "Errore audio")
        XCTAssertEqual(alert.message, "Errore CoreAudio -50 durante start device.")
        XCTAssertEqual(try row(model, "sim.jbl").status, .available)
    }

    func testAlertCopyForNewKinds() {
        XCTAssertEqual(AppAlert.engineFailure(EngineError.notRunning).title, "Impossibile avviare l'audio")
        XCTAssertEqual(AppAlert.engineFailure(EngineError.notRunning, whileRunning: true).title, "Errore audio")
        let profile = AppAlert.profileError(ProfileStoreError.notFound)
        XCTAssertEqual(profile.kind, .profileError)
        XCTAssertEqual(profile.title, "Errore nei profili")
        XCTAssertEqual(profile.message, "Profilo non trovato.")
        XCTAssertEqual(AppAlert.unsupportedFormat(uid: "u", name: "X", issue: .unsupportedStreamFormat).message,
                       "Il dispositivo non usa un formato PCM float compatibile.")
    }

    func testAlertsAreDeduplicated() async {
        let devices = SimulatedAudioSystem.defaultDevices.filter {
            $0.uid != BlackHoleConstants.captureUID && $0.uid != BlackHoleConstants.aggregateUID
        }
        let (model, _) = makeModel(devices: devices)
        await model.start()
        await model.start()
        XCTAssertEqual(model.alerts.count, 1)
        let alert = model.alerts[0]
        model.perform(.dismiss, on: alert)
        XCTAssertTrue(model.alerts.isEmpty)
    }

    func testRestoreDefaultOutput() async throws {
        let (model, sim) = makeModel()
        XCTAssertEqual(model.systemOutputName, "Altoparlanti (simulati)")
        XCTAssertFalse(model.systemOutputIsVirtual)
        await model.start()
        let alert = AppAlert.defaultOutputChanged(newName: "Altoparlanti (simulati)")
        model.perform(.restoreDefaultOutput, on: alert)
        XCTAssertEqual(sim.defaultOutputUID(), BlackHoleConstants.aggregateUID)
        XCTAssertEqual(model.systemOutputName, BlackHoleConstants.aggregateName)
        XCTAssertTrue(model.systemOutputIsVirtual)
    }

    func testAlertCopy() {
        let d = AppAlert.deviceDisconnected(uid: "u", name: "JBL")
        XCTAssertEqual(d.title, "«JBL» si è disconnessa")
        XCTAssertEqual(d.actions, [.dismiss])
        XCTAssertEqual(AppAlert.deviceReconnected(uid: "u", name: "JBL").message,
                       "Volume, ritardo e mute sono stati ripristinati.")
        XCTAssertEqual(AppAlert.unsupportedFormat(uid: "u", name: "X", issue: .rateTooHigh(rate: 384_000)).message,
                       "La frequenza di campionamento 384000 Hz non è supportata (massimo 192.000 Hz).")
        XCTAssertEqual(AppAlert.unsupportedFormat(uid: "u", name: "X", issue: .noOutputChannels).message,
                       "Il dispositivo non ha canali di uscita.")
        let changed = AppAlert.defaultOutputChanged(newName: "AirPods")
        XCTAssertEqual(changed.message,
                       "Ora il suono va a «AirPods» invece che a MultiSpeaker Sync, quindi le casse non ricevono più audio.")
        XCTAssertEqual(changed.actions, [.restoreDefaultOutput, .dismiss])
        XCTAssertEqual(AppAlert.permissionDenied().actions, [.openPrivacySettings, .dismiss])
        let corrupted = AppAlert.profileFileCorrupted(backup: URL(fileURLWithPath: "/tmp/p.json"))
        XCTAssertEqual(corrupted.message,
                       "Il file dei profili era danneggiato. Ne è stata salvata una copia in /tmp/p.json e si riparte con un elenco vuoto.")
    }

    // MARK: - Hot-plug, formats, default output, levels

    func testDisconnectKeepsOthersPlaying() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        await model.start()
        sim.advance(seconds: 0.5)
        sim.simulateDisconnect(uid: "sim.boom")
        XCTAssertEqual(try row(model, "sim.boom").status, .disconnected)
        XCTAssertTrue(try row(model, "sim.boom").isSelected)
        XCTAssertNil(model.engine.pipeline(for: "sim.boom"))
        XCTAssertEqual(model.alerts.filter { $0.kind == .deviceDisconnected(uid: "sim.boom") }.count, 1)
        XCTAssertEqual(model.alerts.first?.title, "«UE BOOM» si è disconnessa")
        let before = sim.recordedOutput(uid: "sim.jbl").count
        sim.advance(seconds: 1)
        let after = sim.recordedOutput(uid: "sim.jbl").dropFirst(before)
        XCTAssertGreaterThan(peak(after), 0.2)
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
    }

    func testReconnectRestoresSettings() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        model.setDelay("sim.boom", ms: 340)
        model.setVolume("sim.boom", 0.6)
        model.setMuted("sim.boom", true)
        await model.start()
        sim.simulateDisconnect(uid: "sim.boom")
        sim.simulateReconnect(uid: "sim.boom")
        let boom = try row(model, "sim.boom")
        XCTAssertEqual(boom.status, .active)
        XCTAssertEqual(boom.delayMs, 340)
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.boom"))
        XCTAssertEqual(pipeline.delayMs, 340, accuracy: 0.001)
        XCTAssertEqual(try effectiveVolume(model, sim, "sim.boom"), 0.6, accuracy: 1e-6)
        XCTAssertTrue(pipeline.isMuted)
        XCTAssertEqual(pipeline.outputSampleRate, 44_100)
        XCTAssertTrue(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.boom") })
        XCTAssertFalse(model.alerts.contains { $0.kind == .deviceDisconnected(uid: "sim.boom") })
        XCTAssertEqual(model.alerts.first { $0.kind == .deviceReconnected(uid: "sim.boom") }?.title,
                       "«UE BOOM» è di nuovo collegata")
    }

    func testReconnectAlertsForEachDevice() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        await model.start()
        sim.simulateDisconnect(uid: "sim.boom")
        sim.simulateReconnect(uid: "sim.boom")
        sim.simulateDisconnect(uid: "sim.jbl")
        sim.simulateReconnect(uid: "sim.jbl")
        XCTAssertTrue(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.boom") })
        XCTAssertTrue(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.jbl") })
        XCTAssertFalse(model.alerts.contains { $0.kind == .deviceDisconnected(uid: "sim.jbl") })
    }

    func testRepeatedDisconnectShowsDisconnectedBanner() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.boom", true)
        await model.start()
        sim.simulateDisconnect(uid: "sim.boom")
        sim.simulateReconnect(uid: "sim.boom")
        sim.simulateDisconnect(uid: "sim.boom")
        XCTAssertEqual(try row(model, "sim.boom").status, .disconnected)
        XCTAssertEqual(model.alerts.first?.kind, .deviceDisconnected(uid: "sim.boom"))
        XCTAssertFalse(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.boom") })
    }

    func testUnsupportedRateClearsReconnectedAlert() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        sim.simulateDisconnect(uid: "sim.jbl")
        sim.simulateReconnect(uid: "sim.jbl")
        sim.simulateSampleRate(16_000, for: "sim.jbl")
        XCTAssertEqual(model.alerts.first?.kind, .unsupportedFormat(uid: "sim.jbl"))
        XCTAssertFalse(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.jbl") })
    }

    func testDeadButStillListedDeviceIsNotReattached() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        model.setDelay("sim.boom", ms: 340)
        model.setVolume("sim.boom", 0.6)
        await model.start()
        // The HAL reports the death before the device leaves the list.
        sim.eventHandler?(.deviceDied(uid: "sim.boom"))
        sim.eventHandler?(.devicesChanged)
        XCTAssertEqual(try row(model, "sim.boom").status, .disconnected)
        XCTAssertNil(model.engine.pipeline(for: "sim.boom"))
        XCTAssertTrue(model.alerts.contains { $0.kind == .deviceDisconnected(uid: "sim.boom") })
        XCTAssertFalse(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.boom") })
        sim.simulateSampleRate(48_000, for: "sim.boom")
        XCTAssertNil(model.engine.pipeline(for: "sim.boom"))
        XCTAssertEqual(try row(model, "sim.boom").status, .disconnected)

        sim.simulateDisconnect(uid: "sim.boom")
        sim.simulateReconnect(uid: "sim.boom")
        XCTAssertEqual(try row(model, "sim.boom").status, .active)
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.boom"))
        XCTAssertEqual(pipeline.delayMs, 340, accuracy: 0.001)
        XCTAssertEqual(try effectiveVolume(model, sim, "sim.boom"), 0.6, accuracy: 1e-6)
        XCTAssertTrue(model.alerts.contains { $0.kind == .deviceReconnected(uid: "sim.boom") })
        XCTAssertFalse(model.alerts.contains { $0.kind == .deviceDisconnected(uid: "sim.boom") })
    }

    /// Death reported while the device stays listed (see `testDeadButStillListedDeviceIsNotReattached`).
    private func makeModelWithDeadBoom() async throws -> (AppModel, SimulatedAudioSystem) {
        let (model, sim) = makeModel()
        model.setSelected("sim.boom", true)
        model.setDelay("sim.boom", ms: 340)
        await model.start()
        sim.eventHandler?(.deviceDied(uid: "sim.boom"))
        sim.eventHandler?(.devicesChanged)
        XCTAssertEqual(try row(model, "sim.boom").status, .disconnected)
        XCTAssertNil(model.engine.pipeline(for: "sim.boom"))
        return (model, sim)
    }

    func testReselectingDeadDeviceReattachesIt() async throws {
        let (model, _) = try await makeModelWithDeadBoom()
        model.setSelected("sim.boom", false)
        model.setSelected("sim.boom", true)
        XCTAssertEqual(try row(model, "sim.boom").status, .active)
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.boom")).delayMs, 340, accuracy: 0.001)
    }

    func testStopAndStartReattachesDeadDevice() async throws {
        let (model, _) = try await makeModelWithDeadBoom()
        model.stop()
        await model.start()
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(try row(model, "sim.boom").status, .active)
        XCTAssertNotNil(model.engine.pipeline(for: "sim.boom"))
    }

    func testLosingCaptureStopsAndReportsMissingDriver() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        sim.simulateDisconnect(uid: BlackHoleConstants.captureUID)
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.captureStatus, .missingDriver)
        XCTAssertTrue(model.alerts.contains { $0.kind == .blackHoleMissing })
        XCTAssertNil(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(try row(model, "sim.jbl").status, .available)
        sim.simulateReconnect(uid: BlackHoleConstants.captureUID)
        XCTAssertEqual(model.captureStatus, .ready(rate: 48_000))
        XCTAssertFalse(model.isRunning) // the user presses Avvia
    }

    func testLosingCaptureDuringSyncTestResetsIt() async throws {
        let (model, sim) = makeModel()
        await model.start()
        await model.setSyncTest(true)
        sim.simulateDisconnect(uid: BlackHoleConstants.captureUID)
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.isSyncTestActive)
        XCTAssertEqual(model.engine.source, .capture)
        XCTAssertEqual(model.captureStatus, .missingDriver)
    }

    func testCaptureListChangeWithoutDeathStopsEngine() async throws {
        let stub = StubAudioSystem()
        let model = makeModel(stub: stub)
        await model.start()
        XCTAssertTrue(model.isRunning)
        // Remove it from the list but deliver only `devicesChanged`.
        let handler = stub.base.eventHandler
        stub.base.eventHandler = { if case .deviceDied = $0 { return }; handler?($0) }
        stub.base.simulateDisconnect(uid: BlackHoleConstants.captureUID)
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.captureStatus, .missingDriver)
        XCTAssertTrue(model.alerts.contains { $0.kind == .blackHoleMissing })
    }

    func testSyncTestOnGeneratorUnaffectedByCaptureEvents() async throws {
        let (model, sim) = makeModel(devices: devicesWithoutBlackHole)
        await model.setSyncTest(true)
        XCTAssertTrue(model.isRunning)
        sim.eventHandler?(.deviceDied(uid: BlackHoleConstants.captureUID))
        sim.eventHandler?(.devicesChanged)
        XCTAssertTrue(model.isRunning)
        XCTAssertTrue(model.isSyncTestActive)
        XCTAssertFalse(model.alerts.contains { $0.kind == .blackHoleMissing })
    }

    func testFailedCaptureRestartResetsSyncTest() async throws {
        let stub = StubAudioSystem()
        let model = makeModel(stub: stub)
        await model.start()
        await model.setSyncTest(true)
        XCTAssertTrue(model.isSyncTestActive)
        stub.inputError = AudioSystemError.osStatus(-50, "start device")
        stub.base.simulateSampleRate(44_100, for: BlackHoleConstants.captureUID)
        await model.pendingRestart?.value
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.isSyncTestActive)
        XCTAssertEqual(model.engine.source, .capture)
        XCTAssertTrue(model.alerts.contains { $0.kind == .engineFailure })
    }

    func testSampleRateChangeRecreatesPipeline() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setDelay("sim.jbl", ms: 150)
        model.setVolume("sim.jbl", 0.7)
        await model.start()
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.jbl")).outputSampleRate, 48_000)
        sim.simulateSampleRate(44_100, for: "sim.jbl")
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(pipeline.outputSampleRate, 44_100)
        XCTAssertEqual(pipeline.delayMs, 150, accuracy: 0.001)
        XCTAssertEqual(try effectiveVolume(model, sim, "sim.jbl"), 0.7, accuracy: 1e-6)
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
        XCTAssertEqual(try row(model, "sim.jbl").sampleRate, 44_100)
        let before = sim.recordedOutput(uid: "sim.jbl").count
        sim.advance(seconds: 1)
        XCTAssertGreaterThan(peak(sim.recordedOutput(uid: "sim.jbl").dropFirst(before)), 0.1)
    }

    func testHandsFreeRateMarksUnsupported() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        await model.start()
        sim.simulateSampleRate(16_000, for: "sim.jbl")
        XCTAssertEqual(try row(model, "sim.jbl").status, .unsupported(.handsFreeMode(rate: 16_000)))
        XCTAssertNil(model.engine.pipeline(for: "sim.jbl"))
        let alert = try XCTUnwrap(model.alerts.first { $0.kind == .unsupportedFormat(uid: "sim.jbl") })
        XCTAssertEqual(alert.title, "«JBL PartyBox On-The-Go» non supporta il formato richiesto")
        XCTAssertEqual(try row(model, "sim.boom").status, .active)
        XCTAssertNotNil(model.engine.pipeline(for: "sim.boom"))
    }

    func testCaptureSampleRateChangeRestartsEngine() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setDelay("sim.jbl", ms: 200)
        await model.start()
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.jbl")).inputSampleRate, 48_000)
        sim.simulateSampleRate(44_100, for: BlackHoleConstants.captureUID)
        await model.pendingRestart?.value
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(model.captureStatus, .ready(rate: 44_100))
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(pipeline.inputSampleRate, 44_100)
        XCTAssertEqual(pipeline.delayMs, 200, accuracy: 0.001)
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
    }

    func testDefaultOutputChangeAlertsOnlyWhenRunning() async throws {
        let (model, sim) = makeModel()
        sim.simulateDefaultOutput(uid: BlackHoleConstants.aggregateUID)
        XCTAssertTrue(model.systemOutputIsVirtual)
        sim.simulateDefaultOutput(uid: "sim.mac")
        XCTAssertTrue(model.alerts.isEmpty)
        XCTAssertEqual(model.systemOutputName, "Altoparlanti (simulati)")
        XCTAssertFalse(model.systemOutputIsVirtual)

        sim.simulateDefaultOutput(uid: BlackHoleConstants.aggregateUID)
        await model.start()
        sim.simulateDefaultOutput(uid: "sim.mac")
        let alert = try XCTUnwrap(model.alerts.first)
        XCTAssertEqual(alert.kind, .defaultOutputChanged)
        XCTAssertEqual(alert.message,
                       "Ora il suono va a «Altoparlanti (simulati)» invece che a MultiSpeaker Sync, quindi le casse non ricevono più audio.")

        model.perform(.restoreDefaultOutput, on: alert)
        XCTAssertEqual(sim.defaultOutputUID(), "com.multispeakersync.virtual")
        XCTAssertTrue(model.systemOutputIsVirtual)
        XCTAssertTrue(model.alerts.isEmpty)
    }

    func testDefaultOutputChangeFromNonVirtualDoesNotAlert() async {
        let (model, sim) = makeModel()
        await model.start()
        sim.simulateDefaultOutput(uid: "sim.jbl")
        XCTAssertTrue(model.alerts.isEmpty)
        XCTAssertEqual(model.systemOutputName, "JBL PartyBox On-The-Go")
    }

    func testRefreshLevelsReflectsAudio() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        advance(sim, seconds: 0.5)
        model.refreshLevels()
        XCTAssertGreaterThan(model.meters.level(for: "sim.jbl"), 0.5)
        XCTAssertGreaterThan(model.meters.inputLevel, 0.5)
        model.setMuted("sim.jbl", true)
        advance(sim, seconds: 3)
        model.refreshLevels()
        XCTAssertLessThan(model.meters.level(for: "sim.jbl"), 0.05)
    }

    /// The speaker list must not change at the meters' 20 Hz rate, or SwiftUI rebuilds
    /// the rows and interrupts a slider drag in progress.
    // MARK: - Speaker's own volume

    /// The Volume slider sets the speaker's own volume and leaves the signal at full level,
    /// so a speaker left low in Impostazioni › Suono doesn't play quiet and hissy.
    func testVolumeSliderDrivesSpeakerOwnVolume() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        model.setVolume("sim.jbl", 0.25)
        XCTAssertEqual(try XCTUnwrap(sim.hardwareVolume(uid: "sim.jbl")), 0.25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.jbl")).volume, 1)
        XCTAssertEqual(try row(model, "sim.jbl").volume, 0.25)
    }

    func testVolumeFallsBackToSignalGainWithoutSpeakerVolume() async throws {
        let (model, sim) = makeModel()
        sim.simulateHardwareVolumeSupport(nil, for: "sim.boom")
        model.setSelected("sim.boom", true)
        await model.start()
        model.setVolume("sim.boom", 0.4)
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.boom")).volume, 0.4)
        XCTAssertNil(sim.hardwareVolume(uid: "sim.boom"))
    }

    func testRowsShowSpeakerOwnVolume() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        sim.simulateHardwareVolumeSupport(0.126, for: "sim.jbl")
        sim.simulateHardwareVolumeSupport(0, for: "sim.mac")   // muted or at zero
        let model = AppModel(system: sim, virtualDevice: SimulatedVirtualDevice(system: sim),
                             profileStore: nil, isSimulated: true)
        XCTAssertEqual(try row(model, "sim.jbl").volume, 0.126, accuracy: 1e-6)
        XCTAssertEqual(try row(model, "sim.mac").volume, 0)
    }

    /// Volume changed while stopped (no listener running): the speaker's current value wins
    /// when it is attached, instead of the app overwriting it.
    func testAttachingAdoptsSpeakerVolumeChangedMeanwhile() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        _ = sim.setHardwareVolume(uid: "sim.jbl", 0.35)
        await model.start()
        XCTAssertEqual(try row(model, "sim.jbl").volume, 0.35, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sim.hardwareVolume(uid: "sim.jbl")), 0.35, accuracy: 1e-6)
    }

    func testExternalSpeakerVolumeChangeMovesSlider() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        sim.simulateHardwareVolumeChange(0.7, for: "sim.jbl")
        XCTAssertEqual(try row(model, "sim.jbl").volume, 0.7, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(model.engine.pipeline(for: "sim.jbl")).volume, 1)
    }

    func testApplyingProfileSetsSpeakerOwnVolume() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(directory: dir)
        try store.load()
        try store.upsert(name: "Cucina", outputs: [
            OutputSettings(deviceUID: "sim.jbl", deviceName: "JBL", delayMs: 0, volume: 0.45, isMuted: false)])
        let sim = SimulatedAudioSystem(clock: .manual)
        let model = AppModel(system: sim, virtualDevice: SimulatedVirtualDevice(system: sim),
                             profileStore: store, isSimulated: true)
        model.applyProfile(id: try XCTUnwrap(model.profiles.first).id)
        XCTAssertEqual(try XCTUnwrap(sim.hardwareVolume(uid: "sim.jbl")), 0.45, accuracy: 1e-6)
    }

    /// A volume set while the speaker is switched off reaches it when it comes back.
    func testVolumeSetWhileSpeakerAbsentIsAppliedOnReturn() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        sim.simulateDisconnect(uid: "sim.jbl")
        model.setVolume("sim.jbl", 0.45)
        sim.simulateReconnect(uid: "sim.jbl")
        XCTAssertEqual(try XCTUnwrap(sim.hardwareVolume(uid: "sim.jbl")), 0.45, accuracy: 1e-6)
        XCTAssertEqual(try row(model, "sim.jbl").volume, 0.45, accuracy: 1e-6)
    }

    func testRefreshLevelsDoesNotChangeRows() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        await model.start()
        advance(sim, seconds: 0.5)
        let before = model.outputs
        model.refreshLevels()
        advance(sim, seconds: 0.1)
        model.refreshLevels()
        XCTAssertEqual(model.outputs, before)
        XCTAssertGreaterThan(model.meters.level(for: "sim.jbl"), 0.5)
    }

    func testSourceRateIsShownInKilohertz() {
        XCTAssertEqual(ContentView.formatRate(48_000), "48")
        XCTAssertEqual(ContentView.formatRate(44_100), "44,1")
        XCTAssertEqual(ContentView.formatRate(96_000), "96")
    }

    func testSegmentedMeterColours() {
        // Segment i covers up to (i + 1) / 16 of the scale; thresholds 0.8 (-12 dBFS) and 0.95 (-3 dBFS).
        XCTAssertEqual(SegmentedLevelMeterView.color(for: 0), .green)
        XCTAssertEqual(SegmentedLevelMeterView.color(for: 11), .green)   // 0.75
        XCTAssertEqual(SegmentedLevelMeterView.color(for: 12), .yellow)  // 0.8125
        XCTAssertEqual(SegmentedLevelMeterView.color(for: 14), .yellow)  // 0.9375
        XCTAssertEqual(SegmentedLevelMeterView.color(for: 15), .red)     // 1.0
    }

    func testLevelMappingAndDecay() {
        XCTAssertEqual(AppModel.level(forPeak: 1), 1, accuracy: 1e-6)
        XCTAssertEqual(AppModel.level(forPeak: 0), 0)
        XCTAssertEqual(AppModel.level(forPeak: 0.001), 0, accuracy: 1e-6) // -60 dBFS
        XCTAssertEqual(AppModel.level(forPeak: pow(10, -12 / 20)), 0.8, accuracy: 1e-5)
        XCTAssertEqual(AppModel.level(forPeak: pow(10, -3 / 20)), 0.95, accuracy: 1e-5)
        // 20 dB/s over a 60 dB span: 0.5 s takes 1/6 off.
        XCTAssertEqual(AppModel.decayedLevel(previous: 0.9, target: 0.1, elapsed: 0.5), 0.9 - 1.0 / 6, accuracy: 1e-5)
        XCTAssertEqual(AppModel.decayedLevel(previous: 0.2, target: 0.7, elapsed: 0.5), 0.7)
        XCTAssertEqual(AppModel.decayedLevel(previous: 0.2, target: 0, elapsed: 10), 0)
    }

    func testRestoreDefaultOutputIsNoOpWithoutVirtualDevice() async {
        let devices = SimulatedAudioSystem.defaultDevices.filter { $0.uid != BlackHoleConstants.aggregateUID }
        let (model, sim) = makeModel(devices: devices)
        let alert = AppAlert.defaultOutputChanged(newName: "Altoparlanti (simulati)")
        model.perform(.restoreDefaultOutput, on: alert)
        XCTAssertEqual(sim.defaultOutputUID(), "sim.mac")
        XCTAssertTrue(model.alerts.isEmpty)
    }

    // MARK: - Sync test

    private var devicesWithoutBlackHole: [AudioDeviceInfo] {
        SimulatedAudioSystem.defaultDevices.filter {
            $0.uid != BlackHoleConstants.captureUID && $0.uid != BlackHoleConstants.aggregateUID
        }
    }

    func testSyncTestStartsEngineWithClicks() async throws {
        let (model, sim) = makeModel(devices: devicesWithoutBlackHole)
        model.setSelected("sim.jbl", true)
        await model.setSyncTest(true)
        XCTAssertTrue(model.isRunning)
        XCTAssertTrue(model.isSyncTestActive)
        XCTAssertEqual(model.engine.source, .testClick)
        XCTAssertTrue(model.alerts.isEmpty)
        sim.advance(seconds: 3)
        let clicks = sim.recordedOutput(uid: "sim.jbl").enumerated().filter { $0.offset % 2 == 0 && abs($0.element) > 0.2 }
        XCTAssertGreaterThanOrEqual(clicks.count, 3)
        let starts = clicks.map(\.offset).reduce(into: [Int]()) { acc, o in
            if acc.last.map({ o - $0 > 2_400 }) ?? true { acc.append(o) }
        }
        XCTAssertEqual(starts.count, 3)
    }

    func testSyncTestRestoresPreviousState() async {
        let (model, _) = makeModel()
        await model.setSyncTest(true)
        XCTAssertTrue(model.isRunning)
        await model.setSyncTest(false)
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.isSyncTestActive)

        await model.start()
        await model.setSyncTest(true)
        XCTAssertEqual(model.engine.source, .testClick)
        await model.setSyncTest(false)
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(model.engine.source, .capture)
    }

    func testClickIntervalClamps() {
        let (model, _) = makeModel()
        model.clickIntervalMs = 100
        XCTAssertEqual(model.clickIntervalMs, 500)
        model.clickIntervalMs = 5_000
        XCTAssertEqual(model.clickIntervalMs, 2_000)
        XCTAssertEqual(model.engine.clickIntervalMs, 2_000)
    }

    func testNudgeDelayClamps() throws {
        let (model, _) = makeModel()
        model.setDelay("sim.jbl", ms: 5)
        model.nudgeDelay("sim.jbl", by: -10)
        XCTAssertEqual(try row(model, "sim.jbl").delayMs, 0)
        model.setDelay("sim.jbl", ms: 1_995)
        model.nudgeDelay("sim.jbl", by: 10)
        XCTAssertEqual(try row(model, "sim.jbl").delayMs, 2_000)
    }

    func testApplySuggestedDelays() async throws {
        let (model, _) = makeModel()
        for uid in ["sim.jbl", "sim.boom", "sim.megaboom"] { model.setSelected(uid, true) }
        await model.start()
        model.applySuggestedDelays()
        XCTAssertEqual(try row(model, "sim.jbl").delayMs, 30)
        XCTAssertEqual(try row(model, "sim.boom").delayMs, 70)
        XCTAssertEqual(try row(model, "sim.megaboom").delayMs, 0)
    }

    // MARK: - Profiles

    private func makeStore() -> ProfileStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AppModelTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ProfileStore(directory: dir)
    }

    private func makeModel(store: ProfileStore) -> (AppModel, SimulatedAudioSystem) {
        let sim = SimulatedAudioSystem(clock: .manual)
        let clock = self.clock
        let model = AppModel(system: sim, virtualDevice: SimulatedVirtualDevice(system: sim),
                             profileStore: store, isSimulated: true, now: { clock.now })
        return (model, sim)
    }

    func testApplyProfileWithMissingDevice() throws {
        let store = makeStore()
        let profile = try store.upsert(name: "Festa", outputs: [
            OutputSettings(deviceUID: "sim.jbl", deviceName: "JBL", delayMs: 30, volume: 1, isMuted: false),
            OutputSettings(deviceUID: "uid.assente", deviceName: "UE BOOM vecchia", delayMs: 70, volume: 0.4, isMuted: true)])
        let (model, _) = makeModel(store: store)
        model.applyProfile(id: profile.id)
        let jbl = try row(model, "sim.jbl")
        XCTAssertTrue(jbl.isSelected)
        XCTAssertEqual(jbl.delayMs, 30)
        let missing = try row(model, "uid.assente")
        XCTAssertEqual(missing.status, .disconnected)
        XCTAssertTrue(missing.isSelected)
        XCTAssertEqual(missing.name, "UE BOOM vecchia")
        XCTAssertEqual(missing.delayMs, 70)
        XCTAssertEqual(missing.volume, 0.4)
        XCTAssertTrue(missing.isMuted)
        XCTAssertEqual(model.currentProfileID, profile.id)
        XCTAssertEqual(store.lastUsedProfileID, profile.id)
    }

    func testApplyProfileDeselectsOthersAndAttachesWhileRunning() async throws {
        let store = makeStore()
        let profile = try store.upsert(name: "Solo boom", outputs: [
            OutputSettings(deviceUID: "sim.boom", deviceName: "UE BOOM", delayMs: 50, volume: 0.5, isMuted: false)])
        let (model, _) = makeModel(store: store)
        model.setSelected("sim.jbl", true)
        await model.start()
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
        model.applyProfile(id: profile.id)
        XCTAssertFalse(try row(model, "sim.jbl").isSelected)
        XCTAssertEqual(try row(model, "sim.jbl").status, .available)
        XCTAssertEqual(try row(model, "sim.boom").status, .active)
        XCTAssertEqual(try row(model, "sim.boom").delayMs, 50)
        XCTAssertEqual(try row(model, "sim.boom").volume, 0.5)
        model.stop()
    }

    func testProfileMissingDeviceReattachesWhenItReturns() async throws {
        let store = makeStore()
        let profile = try store.upsert(name: "P", outputs: [
            OutputSettings(deviceUID: "sim.boom", deviceName: "UE BOOM", delayMs: 70, volume: 1, isMuted: false)])
        let (model, sim) = makeModel(store: store)
        sim.simulateDisconnect(uid: "sim.boom")
        model.applyProfile(id: profile.id)
        await model.start()
        XCTAssertEqual(try row(model, "sim.boom").status, .disconnected)
        sim.simulateReconnect(uid: "sim.boom")
        XCTAssertEqual(try row(model, "sim.boom").status, .active)
        XCTAssertEqual(try row(model, "sim.boom").delayMs, 70)
        model.stop()
    }

    func testSaveProfileCapturesSelectedRows() throws {
        let store = makeStore()
        let (model, _) = makeModel(store: store)
        model.setSelected("sim.jbl", true)
        model.setDelay("sim.jbl", ms: 30)
        model.setSelected("sim.megaboom", true)
        model.setMuted("sim.megaboom", true)
        try model.saveProfile(named: "Test")
        let outputs = try XCTUnwrap(store.profiles.first).outputs
        XCTAssertEqual(outputs.count, 2)
        let jbl = try XCTUnwrap(outputs.first { $0.deviceUID == "sim.jbl" })
        XCTAssertEqual(jbl.delayMs, 30)
        XCTAssertFalse(jbl.isMuted)
        let mega = try XCTUnwrap(outputs.first { $0.deviceUID == "sim.megaboom" })
        XCTAssertTrue(mega.isMuted)
        XCTAssertEqual(model.profiles.map(\.name), ["Test"])
        XCTAssertEqual(model.currentProfileID, store.profiles[0].id)
        XCTAssertEqual(store.lastUsedProfileID, store.profiles[0].id)
    }

    func testSaveProfileIncludesDisconnectedSelectedRows() throws {
        let store = makeStore()
        let (model, sim) = makeModel(store: store)
        model.setSelected("sim.boom", true)
        model.setDelay("sim.boom", ms: 70)
        sim.simulateDisconnect(uid: "sim.boom")
        try model.saveProfile(named: "Con assente")
        let saved = try XCTUnwrap(store.profiles.first?.outputs.first)
        XCTAssertEqual(saved.deviceUID, "sim.boom")
        XCTAssertEqual(saved.delayMs, 70)
        XCTAssertFalse(saved.deviceName.isEmpty)
    }

    func testSaveProfileRejectsEmptyName() {
        let (model, _) = makeModel(store: makeStore())
        XCTAssertThrowsError(try model.saveProfile(named: "  ")) {
            XCTAssertEqual($0 as? ProfileStoreError, .invalidName)
        }
        XCTAssertNil(model.currentProfileID)
    }

    func testDeleteProfileClearsCurrent() throws {
        let store = makeStore()
        let (model, _) = makeModel(store: store)
        try model.saveProfile(named: "A")
        let id = try XCTUnwrap(model.currentProfileID)
        model.deleteProfile(id: id)
        XCTAssertNil(model.currentProfileID)
        XCTAssertTrue(model.profiles.isEmpty)
        XCTAssertTrue(store.profiles.isEmpty)
    }

    func testLastUsedProfileAppliedAtInit() throws {
        let store = makeStore()
        let profile = try store.upsert(name: "P", outputs: [
            OutputSettings(deviceUID: "sim.jbl", deviceName: "JBL", delayMs: 40, volume: 1, isMuted: false)])
        try store.markUsed(id: profile.id)
        let reopened = ProfileStore(directory: store.directory)
        let (model, _) = makeModel(store: reopened)
        XCTAssertEqual(model.currentProfileID, profile.id)
        XCTAssertEqual(try row(model, "sim.jbl").delayMs, 40)
        XCTAssertTrue(try row(model, "sim.jbl").isSelected)
    }

    func testCorruptedProfilesRaiseAlert() throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try "{not json".write(to: store.directory.appendingPathComponent("profiles.json"),
                              atomically: true, encoding: .utf8)
        let (model, _) = makeModel(store: store)
        XCTAssertEqual(model.alerts.first?.kind, .profileFileCorrupted)
        XCTAssertTrue(model.profiles.isEmpty)
    }

    func testSaveProfileFailsWhenStoreUnavailable() throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: store.directory.appendingPathComponent("profiles.json"),
                                                withIntermediateDirectories: true)
        let (model, _) = makeModel(store: store)
        XCTAssertThrowsError(try model.saveProfile(named: "A")) {
            XCTAssertEqual($0 as? ProfileStoreError, .storeUnavailable)
        }
        XCTAssertNil(model.currentProfileID)
    }

    func testDeleteProfileFailureRaisesProfileError() throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: store.directory.appendingPathComponent("profiles.json"),
                                                withIntermediateDirectories: true)
        let (model, _) = makeModel(store: store)
        // The failed load is a profile problem too, not an audio one.
        XCTAssertEqual(model.alerts.map(\.kind), [.profileError])
        model.alerts.forEach { model.perform(.dismiss, on: $0) }
        model.deleteProfile(id: UUID())
        let alert = try XCTUnwrap(model.alerts.first)
        XCTAssertEqual(alert.kind, .profileError)
        XCTAssertEqual(alert.title, "Errore nei profili")
        XCTAssertEqual(alert.message, "Il file dei profili non è leggibile.")
        XCTAssertFalse(model.alerts.contains { $0.kind == .engineFailure })
    }

    func testProfileNameConflictsOnlyWithOtherProfiles() throws {
        let store = makeStore()
        let (model, _) = makeModel(store: store)
        try model.saveProfile(named: "Festa")
        try model.saveProfile(named: "Cena") // current profile is now "Cena"
        XCTAssertTrue(model.profileNameConflicts("Festa"))
        XCTAssertTrue(model.profileNameConflicts("  festa "))
        XCTAssertFalse(model.profileNameConflicts("Cena"))
        XCTAssertFalse(model.profileNameConflicts(" CENA"))
        XCTAssertFalse(model.profileNameConflicts("Nuovo"))
        XCTAssertFalse(model.profileNameConflicts("   "))
    }

    // MARK: - Master volume

    private func makeModel(defaults: UserDefaults?, store: ProfileStore? = nil) -> (AppModel, SimulatedAudioSystem) {
        let sim = SimulatedAudioSystem(clock: .manual)
        let clock = self.clock
        let model = AppModel(system: sim, virtualDevice: SimulatedVirtualDevice(system: sim),
                             profileStore: store, isSimulated: true, now: { clock.now }, defaults: defaults)
        return (model, sim)
    }

    private func makeDefaults() -> UserDefaults {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testMasterVolumeForwardedToPipelines() async throws {
        let (model, sim) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setSelected("sim.boom", true)
        await model.start()
        model.setVolume("sim.boom", 0.5)
        let jblBefore = sim.hardwareVolume(uid: "sim.jbl")
        let boomBefore = sim.hardwareVolume(uid: "sim.boom")
        model.setMasterVolume(0.5)
        XCTAssertEqual(model.masterVolume, 0.5)
        XCTAssertEqual(model.engine.pipeline(for: "sim.jbl")?.masterVolume, 0.5)
        XCTAssertEqual(model.engine.pipeline(for: "sim.boom")?.masterVolume, 0.5)
        XCTAssertEqual(try row(model, "sim.boom").volume, 0.5)
        XCTAssertEqual(sim.hardwareVolume(uid: "sim.jbl"), jblBefore)
        XCTAssertEqual(sim.hardwareVolume(uid: "sim.boom"), boomBefore)
    }

    func testMasterVolumeAppliedToLaterSpeaker() async throws {
        let (model, _) = makeModel()
        model.setMasterVolume(0.3)
        await model.start()
        model.setSelected("sim.jbl", true)
        XCTAssertEqual(model.engine.pipeline(for: "sim.jbl")?.masterVolume, 0.3)
    }

    func testMasterVolumeClamps() {
        let (model, _) = makeModel()
        model.setMasterVolume(1.5)
        XCTAssertEqual(model.masterVolume, 1)
        model.setMasterVolume(.nan)
        XCTAssertEqual(model.masterVolume, 0)
    }

    func testMasterVolumeRemembered() {
        let defaults = makeDefaults()
        let (first, _) = makeModel(defaults: defaults)
        first.setMasterVolume(0.7)
        let (second, _) = makeModel(defaults: defaults)
        XCTAssertEqual(second.masterVolume, 0.7)
        XCTAssertEqual(second.engine.masterVolume, 0.7)
        let (fresh, _) = makeModel(defaults: makeDefaults())
        XCTAssertEqual(fresh.masterVolume, 1)

        let corrupt = makeDefaults()
        corrupt.set("x", forKey: AppModel.masterVolumeKey)
        XCTAssertEqual(makeModel(defaults: corrupt).0.masterVolume, 1)
        corrupt.set(5, forKey: AppModel.masterVolumeKey)
        XCTAssertEqual(makeModel(defaults: corrupt).0.masterVolume, 1)
    }

    func testProfileSavesAndRestoresMaster() throws {
        let store = makeStore()
        let (model, _) = makeModel(store: store)
        model.setMasterVolume(0.6)
        model.setSelected("sim.jbl", true)
        try model.saveProfile(named: "M")
        model.setMasterVolume(1)
        let id = try XCTUnwrap(model.profiles.first { $0.name == "M" }?.id)
        model.applyProfile(id: id)
        XCTAssertEqual(model.masterVolume, 0.6)
    }

    func testLegacyProfileKeepsMaster() throws {
        let store = makeStore()
        let profile = try store.upsert(name: "Vecchio", outputs: [
            OutputSettings(deviceUID: "sim.jbl", deviceName: "JBL", delayMs: 0, volume: 1, isMuted: false)])
        let (model, _) = makeModel(store: store)
        model.setMasterVolume(0.4)
        model.applyProfile(id: profile.id)
        XCTAssertEqual(model.masterVolume, 0.4)
    }
}
