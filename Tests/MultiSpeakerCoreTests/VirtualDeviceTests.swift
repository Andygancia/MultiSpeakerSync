import XCTest
@testable import MultiSpeakerCore

final class VirtualDeviceTests: XCTestCase {
    func testCaptureUIDPresentOnlyWithBlackHole() {
        let sim = SimulatedAudioSystem(clock: .manual); let v = SimulatedVirtualDevice(system: sim)
        XCTAssertEqual(v.captureDeviceUID(in: sim.devices()), "BlackHole2ch_UID")
        let noBH = SimulatedAudioSystem(clock: .manual, devices: SimulatedAudioSystem.defaultDevices.filter { $0.uid != "BlackHole2ch_UID" })
        XCTAssertNil(SimulatedVirtualDevice(system: noBH).captureDeviceUID(in: noBH.devices()))
    }

    func testInternalUIDsCoverCaptureAndPublished() {
        let sim = SimulatedAudioSystem(clock: .manual); let v = SimulatedVirtualDevice(system: sim)
        XCTAssertEqual(v.internalUIDs(in: sim.devices()), ["BlackHole2ch_UID", "com.multispeakersync.virtual"])
        XCTAssertEqual(v.displayName, "MultiSpeaker Sync")
    }

    func testEnsurePublishedOutputReusesExistingOrThrowsWithoutBlackHole() throws {
        let sim = SimulatedAudioSystem(clock: .manual); let v = SimulatedVirtualDevice(system: sim)
        XCTAssertEqual(try v.ensurePublishedOutput(), "com.multispeakersync.virtual")
        XCTAssertEqual(v.publishedOutputUID(in: sim.devices()), "com.multispeakersync.virtual")
        let none = SimulatedAudioSystem(clock: .manual, devices: SimulatedAudioSystem.defaultDevices.filter {
            $0.uid != "BlackHole2ch_UID" && $0.uid != "com.multispeakersync.virtual" })
        XCTAssertThrowsError(try SimulatedVirtualDevice(system: none).ensurePublishedOutput())
    }
}
