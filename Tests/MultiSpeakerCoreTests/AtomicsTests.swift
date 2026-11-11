import XCTest
import Dispatch
@testable import MultiSpeakerCore

final class AtomicsTests: XCTestCase {
    func testIntAddReturnsOldValue() {
        let a = RTAtomicInt(5)
        XCTAssertEqual(a.add(3), 5); XCTAssertEqual(a.load(), 8)
        XCTAssertEqual(a.exchange(0), 8); XCTAssertEqual(a.load(), 0)
    }
    func testFloatRoundTripsBitExact() {
        let f = RTAtomicFloat(0.25); f.store(-0.8125)
        XCTAssertEqual(f.load(), -0.8125); XCTAssertEqual(f.exchange(0), -0.8125)
    }
    func testConcurrentAddsAreNotLost() {
        let a = RTAtomicInt()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in for _ in 0..<100_000 { a.add(1) } }
        XCTAssertEqual(a.load(), 800_000)
    }
}
