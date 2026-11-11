import XCTest
@testable import MultiSpeakerCore

final class DelayMathTests: XCTestCase {
    func testFramesAndMsConversion() {
        XCTAssertEqual(DelayMath.frames(forMs: 100, sampleRate: 48_000), 4_800)
        XCTAssertEqual(DelayMath.frames(forMs: 10, sampleRate: 44_100), 441)
        XCTAssertEqual(DelayMath.frames(forMs: 2_000, sampleRate: 48_000), 96_000)
        XCTAssertEqual(DelayMath.frames(forMs: 0.01, sampleRate: 48_000), 0)
        XCTAssertEqual(DelayMath.ms(forFrames: 441, sampleRate: 44_100), 10, accuracy: 1e-9)
    }

    func testFramesIsPureConversionAboveDelayCap() {
        XCTAssertEqual(DelayMath.frames(forMs: 2_560, sampleRate: 48_000), 122_880)
    }

    func testFramesReturnsZeroForInvalidInput() {
        XCTAssertEqual(DelayMath.frames(forMs: -5, sampleRate: 48_000), 0)
        XCTAssertEqual(DelayMath.frames(forMs: .nan, sampleRate: 48_000), 0)
        XCTAssertEqual(DelayMath.frames(forMs: .infinity, sampleRate: 48_000), 0)
        XCTAssertEqual(DelayMath.frames(forMs: 100, sampleRate: 0), 0)
    }

    func testClamp() {
        XCTAssertEqual(DelayMath.clampDelayMs(-5), 0)
        XCTAssertEqual(DelayMath.clampDelayMs(2_500), 2_000)
        XCTAssertEqual(DelayMath.clampDelayMs(.nan), 0)
        XCTAssertEqual(DelayMath.clampDelayMs(.infinity), 2_000)
        XCTAssertEqual(DelayMath.clampDelayMs(123.4), 123.4)
    }

    func testNormalizedSubtractsMinimum() {
        XCTAssertEqual(DelayMath.normalized(["a": 120, "b": 300, "c": 80]), ["a": 40, "b": 220, "c": 0])
        XCTAssertEqual(DelayMath.normalized([:]), [:])
    }

    func testSuggestedDelaysAlignToSlowestDevice() {
        XCTAssertEqual(DelayMath.suggestedDelays(latenciesMs: ["jbl": 220, "boom": 180, "mega": 250]),
                       ["jbl": 30, "boom": 70, "mega": 0])
        XCTAssertEqual(DelayMath.suggestedDelays(latenciesMs: ["a": 0, "b": 3_000]), ["a": 2_000, "b": 0])
    }
}
