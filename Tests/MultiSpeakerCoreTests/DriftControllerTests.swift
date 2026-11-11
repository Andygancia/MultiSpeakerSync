import XCTest
@testable import MultiSpeakerCore

final class DriftControllerTests: XCTestCase {
    func testOnTargetGivesUnity() {
        var d = DriftController(targetFrames: 4_800)
        for _ in 0..<1_000 { _ = d.update(fillFrames: 4_800) }
        XCTAssertEqual(d.update(fillFrames: 4_800), 1.0, accuracy: 1e-9)
    }

    func testOverfullSpeedsUpUnderfullSlowsDown() {
        var d = DriftController(targetFrames: 4_800)
        var v = 1.0
        for _ in 0..<500 { v = d.update(fillFrames: 6_000) }
        XCTAssertGreaterThan(v, 1.0)
        d.reset()
        for _ in 0..<500 { v = d.update(fillFrames: 3_000) }
        XCTAssertLessThan(v, 1.0)
    }

    func testCorrectionIsClamped() {
        var d = DriftController(targetFrames: 4_800)
        var v = 1.0
        for _ in 0..<10_000 { v = d.update(fillFrames: 1_000_000) }
        XCTAssertLessThanOrEqual(v, 1.005 + 1e-12)
        d.reset()
        for _ in 0..<10_000 { v = d.update(fillFrames: 0) }
        XCTAssertGreaterThanOrEqual(v, 0.995 - 1e-12)
    }
}
