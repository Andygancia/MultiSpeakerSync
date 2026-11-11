import XCTest
@testable import MultiSpeakerCore

final class ResamplerTests: XCTestCase {
    private func write(_ rb: StereoRingBuffer, _ samples: [Float]) {
        samples.withUnsafeBufferPointer { _ = rb.write($0.baseAddress!, frames: samples.count / 2) }
    }

    func testUnityRatioReproducesInputDelayedByLatency() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 4_096)
        var input = [Float](repeating: 0, count: 2_000 * 2)
        for i in 0..<2_000 { input[2 * i] = Float(i); input[2 * i + 1] = -Float(i) }
        write(rb, input)
        let rs = HermiteResampler(maxOutputFrames: 1_000)
        var out = [Float](repeating: 99, count: 1_000 * 2)
        out.withUnsafeMutableBufferPointer { rs.render(into: $0.baseAddress!, frames: 1_000, ratio: 1.0, source: rb) }
        let lat = HermiteResampler.latencyFrames
        for i in 0..<lat { XCTAssertEqual(out[2 * i], 0, accuracy: 1e-4) }
        for i in lat..<1_000 {
            XCTAssertEqual(out[2 * i], Float(i - lat), accuracy: 1e-4)
            XCTAssertEqual(out[2 * i + 1], -Float(i - lat), accuracy: 1e-4)
        }
    }

    func testConsumptionMatchesRatio() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 65_536)
        let rs = HermiteResampler(maxOutputFrames: 512)
        let ratio = 44_100.0 / 48_000.0
        let chunk = [Float](repeating: 0.25, count: 1_024 * 2)
        var out = [Float](repeating: 0, count: 512 * 2)
        var consumed = 0
        var rendered = 0
        while rendered < 48_000 {
            write(rb, chunk)
            let n = min(512, 48_000 - rendered)
            let before = rb.availableFrames
            out.withUnsafeMutableBufferPointer { rs.render(into: $0.baseAddress!, frames: n, ratio: ratio, source: rb) }
            consumed += before - rb.availableFrames
            rendered += n
            // keep fill bounded
            _ = rb.discard(frames: max(0, rb.availableFrames - 2_048))
        }
        XCTAssertEqual(rb.underrunCount, 0)
        XCTAssertTrue((44_095...44_105).contains(consumed), "consumed \(consumed)")
    }

    func testPreservesFrequency44_1To48() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 65_536)
        let inFrames = 44_200
        var input = [Float](repeating: 0, count: inFrames * 2)
        for i in 0..<inFrames {
            let s = Float(sin(2 * Double.pi * 1_000 * Double(i) / 44_100))
            input[2 * i] = s; input[2 * i + 1] = s
        }
        write(rb, input)
        let rs = HermiteResampler(maxOutputFrames: 512)
        var all = [Float]()
        var out = [Float](repeating: 0, count: 512 * 2)
        var rendered = 0
        while rendered < 48_000 {
            let n = min(512, 48_000 - rendered)
            out.withUnsafeMutableBufferPointer { rs.render(into: $0.baseAddress!, frames: n, ratio: 44_100.0 / 48_000.0, source: rb) }
            for i in 0..<n { all.append(out[2 * i]) }
            rendered += n
        }
        var crossings = 0
        for i in 1..<all.count where all[i - 1] < 0 && all[i] >= 0 { crossings += 1 }
        XCTAssertTrue((999...1_001).contains(crossings), "crossings \(crossings)")
    }
}
