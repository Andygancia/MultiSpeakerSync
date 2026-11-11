import XCTest
@testable import MultiSpeakerCore

final class FormatValidatorTests: XCTestCase {
    func testValidateOutput() {
        XCTAssertNil(FormatValidator.validateOutput(.fake(rate: 44_100)))
        XCTAssertNil(FormatValidator.validateOutput(.fake(rate: 48_000)))
        XCTAssertNil(FormatValidator.validateOutput(.fake(rate: 96_000)))
        XCTAssertEqual(FormatValidator.validateOutput(.fake(rate: 16_000)), .handsFreeMode(rate: 16_000))
        XCTAssertEqual(FormatValidator.validateOutput(.fake(rate: 384_000)), .rateTooHigh(rate: 384_000))
        XCTAssertEqual(FormatValidator.validateOutput(.fake(out: 0)), .noOutputChannels)
    }

    func testInternalDevicesAreNeverOutputCandidates() {
        let all: [AudioDeviceInfo] = [.fake(uid: "BlackHole2ch_UID", name: "BlackHole 2ch"),
            .fake(uid: "com.multispeakersync.virtual", name: "MultiSpeaker Sync", transport: .aggregate),
            .fake(uid: "mic", out: 0), .fake(uid: "mac", name: "Altoparlanti MacBook Pro", transport: .builtIn),
            .fake(uid: "jbl", name: "JBL PartyBox On-The-Go", transport: .bluetooth)]
        let c = FormatValidator.outputCandidates(all, internalUIDs: ["BlackHole2ch_UID", "com.multispeakersync.virtual"])
        XCTAssertEqual(c.map(\.uid), ["jbl", "mac"])
    }
}
