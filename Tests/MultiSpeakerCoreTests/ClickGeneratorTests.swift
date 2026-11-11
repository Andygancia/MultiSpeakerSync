import XCTest
@testable import MultiSpeakerCore

final class ClickGeneratorTests: XCTestCase {
    func testClickTimingAndShape() {
        var gen = ClickGenerator(sampleRate: 48_000)
        let total = 3 * 48_000
        var out = [Float](repeating: 0, count: total * 2)
        var done = 0
        out.withUnsafeMutableBufferPointer { buf in
            while done < total {
                let n = min(333, total - done)
                gen.render(into: buf.baseAddress! + done * 2, frames: n)
                done += n
            }
        }
        let bursts = [0, 48_000, 96_000, 144_000]
        var nonZero = 0
        for frame in 0..<total {
            let l = out[2 * frame], r = out[2 * frame + 1]
            XCTAssertEqual(l, r, "L != R at \(frame)")
            XCTAssertLessThanOrEqual(abs(l), 0.8)
            let inBurst = bursts.contains { frame >= $0 && frame < $0 + 720 }
            if !inBurst { XCTAssertEqual(l, 0, "non-zero outside burst at \(frame)") }
            if l != 0 { nonZero += 1 }
        }
        XCTAssertGreaterThan(nonZero, 3 * 600, "bursts should actually sound")
        XCTAssertGreaterThan(out[2 * 12], 0.3, "click starts at full level")
    }
}
