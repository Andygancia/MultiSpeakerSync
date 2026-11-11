import XCTest
@testable import MultiSpeakerCore

final class SimulatedAudioSystemTests: XCTestCase {
    func testDisconnectStopsIOAndEmitsEventsSynchronously() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        var events: [AudioSystemEvent] = []
        sim.eventHandler = { events.append($0) }
        _ = try sim.startOutput(uid: "sim.jbl") { _, _, _ in }
        sim.advance(seconds: 0.1)
        let recorded = sim.recordedOutput(uid: "sim.jbl").count
        XCTAssertGreaterThan(recorded, 0)

        sim.simulateDisconnect(uid: "sim.jbl")
        XCTAssertEqual(events, [.deviceDied(uid: "sim.jbl"), .devicesChanged])
        XCTAssertFalse(sim.devices().contains { $0.uid == "sim.jbl" })
        sim.advance(seconds: 0.1)
        XCTAssertEqual(sim.recordedOutput(uid: "sim.jbl").count, recorded)
        XCTAssertThrowsError(try sim.startOutput(uid: "sim.jbl") { _, _, _ in })

        sim.simulateReconnect(uid: "sim.jbl")
        XCTAssertTrue(sim.devices().contains { $0.uid == "sim.jbl" })
        sim.simulateSampleRate(44_100, for: "sim.jbl")
        sim.simulateDefaultOutput(uid: "sim.jbl")
        XCTAssertEqual(events.suffix(3), [.devicesChanged, .sampleRateChanged(uid: "sim.jbl", rate: 44_100),
                                          .defaultOutputChanged(uid: "sim.jbl")])
        XCTAssertEqual(sim.devices().first { $0.uid == "sim.jbl" }?.nominalSampleRate, 44_100)
        XCTAssertEqual(sim.defaultOutputUID(), "sim.jbl")
    }

    func testClockSkewChangesCallbackRate() throws {
        let sim = SimulatedAudioSystem(clock: .manual)
        sim.setClockSkew(1.01, for: "sim.megaboom")
        _ = try sim.startOutput(uid: "sim.jbl") { _, _, _ in }
        _ = try sim.startOutput(uid: "sim.megaboom") { _, _, _ in }
        sim.advance(seconds: 10)
        let nominal = sim.recordedOutput(uid: "sim.jbl").count / 2
        let skewed = sim.recordedOutput(uid: "sim.megaboom").count / 2
        XCTAssertEqual(Double(nominal), 480_000, accuracy: 512)
        XCTAssertEqual(Double(skewed), 484_800, accuracy: 512)
    }

    func testRealtimeClockRunsCallbacks() throws {
        let sim = SimulatedAudioSystem(clock: .realtime)
        let frames = RTAtomicInt(0)
        let handle = try sim.startInput(uid: BlackHoleConstants.captureUID) { _, n, channels in
            XCTAssertEqual(channels, 2)
            frames.add(n)
        }
        Thread.sleep(forTimeInterval: 0.3)
        sim.stop(handle)
        // ~14_400 frames expected; generous bounds for a loaded CI machine.
        XCTAssertGreaterThan(frames.load(), 4_800)
        XCTAssertLessThan(frames.load(), 30_000)
    }

    func testTimerDrivenInputDeliversSilenceInBlocks() {
        let frames = RTAtomicInt(0)
        let nonSilent = RTAtomicBool(false)
        let input = TimerDrivenInput(sampleRate: 48_000) { data, n, channels in
            XCTAssertEqual(n, 256)
            XCTAssertEqual(channels, 2)
            for i in 0..<(n * channels) where data[i] != 0 { nonSilent.store(true) }
            frames.add(n)
        }
        input.start()
        Thread.sleep(forTimeInterval: 0.3)
        input.stop()
        let afterStop = frames.load()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(frames.load(), afterStop, "no callbacks after stop")
        XCTAssertGreaterThan(afterStop, 4_800)
        XCTAssertLessThan(afterStop, 30_000)
        XCTAssertFalse(nonSilent.load())
    }
}
