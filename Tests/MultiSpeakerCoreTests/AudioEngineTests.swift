import CoreAudio
import XCTest
@testable import MultiSpeakerCore

final class AudioEngineTests: XCTestCase {
    private let capture = BlackHoleConstants.captureUID

    private func left(_ interleaved: [Float]) -> [Float] {
        stride(from: 0, to: interleaved.count, by: 2).map { interleaved[$0] }
    }

    private func peak(_ samples: some Collection<Float>) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    func testSamplesReachAllOutputs() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: capture)
        try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000)
        try engine.addOutput(uid: "sim.mac", outputSampleRate: 48_000)
        sim.advance(seconds: 1)
        XCTAssertGreaterThan(peak(sim.recordedOutput(uid: "sim.jbl")), 0.2)
        XCTAssertGreaterThan(peak(sim.recordedOutput(uid: "sim.mac")), 0.2)
        XCTAssertGreaterThan(engine.readInputPeak(), 0.2)
        XCTAssertEqual(engine.inputSampleRate, 48_000)
        XCTAssertTrue(engine.isRunning)
    }

    func testPerOutputDelay() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        sim.inputSignal = { frame in frame == 24_000 ? (1, 1) : (0, 0) }
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: capture)
        try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000).delayMs = 0
        try engine.addOutput(uid: "sim.mac", outputSampleRate: 48_000).delayMs = 300
        sim.advance(seconds: 2)
        let jbl = try XCTUnwrap(left(sim.recordedOutput(uid: "sim.jbl")).firstIndex { abs($0) > 0.5 })
        let mac = try XCTUnwrap(left(sim.recordedOutput(uid: "sim.mac")).firstIndex { abs($0) > 0.5 })
        XCTAssertEqual(Double(mac - jbl), 14_400, accuracy: 48)
    }

    func testDifferentOutputRates() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        sim.inputSignal = { frame in
            let s = Float(0.5 * sin(2 * Double.pi * 1_000 * Double(frame) / 48_000))
            return (s, s)
        }
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: capture)
        try engine.addOutput(uid: "sim.boom", outputSampleRate: 44_100)
        try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000)
        sim.advance(seconds: 2)
        for (uid, rate) in [("sim.boom", 44_100), ("sim.jbl", 48_000)] {
            let l = left(sim.recordedOutput(uid: uid))
            XCTAssertGreaterThanOrEqual(l.count, rate * 2 - 512, uid)
            let lastSecond = Array(l.suffix(rate))
            var crossings = 0
            for i in 1..<lastSecond.count where lastSecond[i - 1] < 0 && lastSecond[i] >= 0 {
                crossings += 1
            }
            XCTAssertEqual(Double(crossings), 1_000, accuracy: 2, uid)
        }
    }

    func testRemoveOutputWhileRunning() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: capture)
        try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000)
        try engine.addOutput(uid: "sim.mac", outputSampleRate: 48_000)
        sim.advance(seconds: 0.5)
        engine.removeOutput(uid: "sim.mac")
        XCTAssertNil(engine.pipeline(for: "sim.mac"))
        let macCount = sim.recordedOutput(uid: "sim.mac").count
        let jblCount = sim.recordedOutput(uid: "sim.jbl").count
        XCTAssertGreaterThan(macCount, 0)
        sim.advance(seconds: 0.5)
        let jbl = sim.recordedOutput(uid: "sim.jbl")
        XCTAssertGreaterThan(peak(jbl[jblCount...]), 0.2)
        XCTAssertEqual(sim.recordedOutput(uid: "sim.mac").count, macCount)
    }

    func testNinthOutputThrows() throws {
        let outputs = (1...9).map { AudioDeviceInfo.fake(uid: "out\($0)", name: "Out \($0)") }
        let blackHole = AudioDeviceInfo.fake(uid: capture, name: "BlackHole 2ch", transport: .virtual, in: 2)
        let sim = SimulatedAudioSystem(clock: .manual, devices: [blackHole] + outputs)
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: capture)
        for i in 1...8 {
            try engine.addOutput(uid: "out\(i)", outputSampleRate: 48_000)
        }
        XCTAssertThrowsError(try engine.addOutput(uid: "out9", outputSampleRate: 48_000)) { error in
            XCTAssertEqual(error as? EngineError, .tooManyOutputs)
        }
        XCTAssertNil(engine.pipeline(for: "out9"))
    }

    func testTestClickWithoutCapture() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: nil)
        engine.source = .testClick
        try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000)
        sim.advance(seconds: 3)
        let l = left(sim.recordedOutput(uid: "sim.jbl"))
        var onsets: [Int] = []
        var i = 0
        while i < l.count {
            if abs(l[i]) > 0.1 {
                onsets.append(i)
                i += 24_000   // skip the rest of this click
            } else {
                i += 1
            }
        }
        XCTAssertEqual(onsets.count, 3, "onsets: \(onsets)")
        for k in 1..<onsets.count {
            XCTAssertEqual(Double(onsets[k] - onsets[k - 1]), 48_000, accuracy: 48)
        }
    }

    func testOutputsAddedBeforeStartAdoptCaptureRate() throws {
        let blackHole = AudioDeviceInfo.fake(uid: capture, name: "BlackHole 2ch", transport: .virtual,
                                             in: 2, rate: 44_100)
        let jbl = AudioDeviceInfo.fake(uid: "sim.jbl", name: "JBL", transport: .bluetooth, rate: 48_000)
        let sim = SimulatedAudioSystem(clock: .manual, devices: [blackHole, jbl])
        sim.inputSignal = { frame in
            let s = Float(0.5 * sin(2 * Double.pi * 440 * Double(frame) / 44_100))
            return (s, s)
        }
        let engine = AudioEngine(system: sim)
        let early = try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000)
        early.delayMs = 120
        early.volume = 0.4
        early.isMuted = true

        try engine.start(captureUID: capture)
        XCTAssertEqual(engine.inputSampleRate, 44_100)
        let pipeline = try XCTUnwrap(engine.pipeline(for: "sim.jbl"))
        XCTAssertEqual(pipeline.inputSampleRate, 44_100)
        XCTAssertEqual(pipeline.outputSampleRate, 48_000)
        XCTAssertEqual(pipeline.delayMs, 120, accuracy: 0.001)
        XCTAssertEqual(pipeline.volume, 0.4, accuracy: 0.0001)
        XCTAssertTrue(pipeline.isMuted)

        pipeline.isMuted = false
        sim.advance(seconds: 2)
        let lastSecond = Array(left(sim.recordedOutput(uid: "sim.jbl")).suffix(48_000))
        var crossings = 0
        for i in 1..<lastSecond.count where lastSecond[i - 1] < 0 && lastSecond[i] >= 0 {
            crossings += 1
        }
        XCTAssertEqual(Double(crossings), 440, accuracy: 2)
    }

    func testErrorDescriptionsAreItalian() {
        XCTAssertEqual(AudioSystemError.deviceNotFound("x.uid").localizedDescription, "Dispositivo non trovato (x.uid).")
        XCTAssertEqual(AudioSystemError.osStatus(-50, "start device").localizedDescription,
                       "Errore CoreAudio -50 durante start device.")
        XCTAssertEqual(AudioSystemError.permissionDenied.localizedDescription, "Accesso al microfono negato.")
        XCTAssertEqual(AudioSystemError.unsupportedStreamFormat("lpcm 16 bit").localizedDescription,
                       "Formato audio non supportato: lpcm 16 bit.")
        XCTAssertEqual(EngineError.tooManyOutputs.localizedDescription, "Puoi usare al massimo 8 casse contemporaneamente.")
        XCTAssertEqual(EngineError.alreadyRunning.localizedDescription, "L'audio è già in esecuzione.")
        XCTAssertEqual(EngineError.notRunning.localizedDescription, "L'audio non è in esecuzione.")
    }

    func testUnsupportedFormatErrorsAreRecognized() {
        XCTAssertTrue(AudioSystemError.unsupportedStreamFormat("x").isUnsupportedFormat)
        XCTAssertTrue(AudioSystemError.osStatus(Int32(kAudioDeviceUnsupportedFormatError), "start device").isUnsupportedFormat)
        XCTAssertFalse(AudioSystemError.osStatus(-50, "start device").isUnsupportedFormat)
        XCTAssertFalse(AudioSystemError.permissionDenied.isUnsupportedFormat)
    }

    func testMasterAppliesToExistingAndNewOutputs() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        let engine = AudioEngine(system: sim)
        try engine.start(captureUID: capture)
        try engine.addOutput(uid: "sim.jbl", outputSampleRate: 48_000)
        engine.masterVolume = 0.4
        XCTAssertEqual(try XCTUnwrap(engine.pipeline(for: "sim.jbl")).masterVolume, 0.4)
        try engine.addOutput(uid: "sim.mac", outputSampleRate: 48_000)
        XCTAssertEqual(try XCTUnwrap(engine.pipeline(for: "sim.mac")).masterVolume, 0.4)
    }
}
