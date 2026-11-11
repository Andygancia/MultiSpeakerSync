import XCTest
@testable import MultiSpeakerCore
@testable import MultiSpeakerUI

/// `AudioSystem` that forwards to a simulated system but fails every `startInput`.
private final class ThrowingInputSystem: AudioSystem {
    let base = SimulatedAudioSystem(clock: .manual)
    let error: Error
    init(error: Error) { self.error = error }
    var eventHandler: ((AudioSystemEvent) -> Void)? {
        get { base.eventHandler }
        set { base.eventHandler = newValue }
    }
    func devices() -> [AudioDeviceInfo] { base.devices() }
    func defaultOutputUID() -> String? { base.defaultOutputUID() }
    func setDefaultOutput(uid: String) throws { try base.setDefaultOutput(uid: uid) }
    func startInput(uid: String, callback: @escaping InputCallback) throws -> IOHandle { throw error }
    func startOutput(uid: String, callback: @escaping OutputCallback) throws -> IOHandle {
        try base.startOutput(uid: uid, callback: callback)
    }
    func startGenerator(sampleRate: Double, callback: @escaping InputCallback) throws -> IOHandle {
        try base.startGenerator(sampleRate: sampleRate, callback: callback)
    }
    func stop(_ handle: IOHandle) { base.stop(handle) }
}

@MainActor
final class AppModelTests: XCTestCase {
    private func makeModel(devices: [AudioDeviceInfo] = SimulatedAudioSystem.defaultDevices)
        -> (AppModel, SimulatedAudioSystem) {
        let sim = SimulatedAudioSystem(clock: .manual, devices: devices)
        let model = AppModel(system: sim, virtualDevice: SimulatedVirtualDevice(system: sim),
                             profileStore: nil, isSimulated: true)
        return (model, sim)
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
        let (model, _) = makeModel()
        model.setSelected("sim.jbl", true)
        model.setDelay("sim.jbl", ms: 120)
        model.setVolume("sim.jbl", 0.5)
        model.setMuted("sim.jbl", true)
        await model.start()
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(pipeline.delayMs, 120, accuracy: 0.001)
        XCTAssertEqual(pipeline.volume, 0.5)
        XCTAssertTrue(pipeline.isMuted)
        XCTAssertEqual(try row(model, "sim.jbl").status, .active)
    }

    func testVolumeAndMuteForwarded() async throws {
        let (model, _) = makeModel()
        await model.start()
        model.setSelected("sim.jbl", true)
        model.setVolume("sim.jbl", 0.25)
        let pipeline = try XCTUnwrap(model.engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(pipeline.volume, 0.25)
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
    }

    func testPermissionDeniedRaisesAlert() async {
        let system = ThrowingInputSystem(error: AudioSystemError.permissionDenied)
        let model = AppModel(system: system, virtualDevice: SimulatedVirtualDevice(system: system.base),
                             profileStore: nil, isSimulated: true)
        await model.start()
        XCTAssertEqual(model.alerts.first?.kind, .permissionDenied)
        XCTAssertEqual(model.alerts.first?.title, "Accesso all'audio negato")
        XCTAssertEqual(model.captureStatus, .permissionDenied)
        XCTAssertFalse(model.isRunning)
    }

    func testOtherErrorsRaiseEngineFailure() async {
        let system = ThrowingInputSystem(error: AudioSystemError.osStatus(-1, "boom"))
        let model = AppModel(system: system, virtualDevice: SimulatedVirtualDevice(system: system.base),
                             profileStore: nil, isSimulated: true)
        await model.start()
        XCTAssertEqual(model.alerts.first?.kind, .engineFailure)
        XCTAssertEqual(model.alerts.first?.title, "Impossibile avviare l'audio")
        XCTAssertFalse(model.isRunning)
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
}
