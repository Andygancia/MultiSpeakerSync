import XCTest
@testable import MultiSpeakerCore

final class ResamplerTests: XCTestCase {
    private func write(_ rb: StereoRingBuffer, _ samples: [Float]) {
        samples.withUnsafeBufferPointer { _ = rb.write($0.baseAddress!, frames: samples.count / 2) }
    }

    func testUnityRatioReproducesInputDelayedByLatency() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 8_192)
        let frames = 4_000
        var input = [Float](repeating: 0, count: frames * 2)
        func tone(_ i: Int) -> Float { 0.5 * Float(sin(2 * Double.pi * 1_000 * Double(i) / 48_000)) }
        for i in 0..<frames { input[2 * i] = tone(i); input[2 * i + 1] = -tone(i) }
        write(rb, input)
        let rs = SincResampler(maxOutputFrames: 2_000)
        var out = [Float](repeating: 99, count: 2_000 * 2)
        out.withUnsafeMutableBufferPointer { rs.render(into: $0.baseAddress!, frames: 2_000, ratio: 1.0, source: rb) }
        let lat = SincResampler.latencyFrames
        // Past the filter's start-up transient, output = input delayed by `latencyFrames`.
        for i in (lat + SincResampler.taps)..<2_000 {
            XCTAssertEqual(out[2 * i], tone(i - lat), accuracy: 1e-4)
            XCTAssertEqual(out[2 * i + 1], -tone(i - lat), accuracy: 1e-4)
        }
    }

    func testConsumptionMatchesRatio() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 65_536)
        let ratio = 44_100.0 / 48_000.0
        let rs = SincResampler(maxOutputFrames: 512, nominalRatio: ratio)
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
        let rs = SincResampler(maxOutputFrames: 512, nominalRatio: 44_100.0 / 48_000.0)
        var all = [Float]()
        var out = [Float](repeating: 0, count: 512 * 2)
        var rendered = 0
        while rendered < 48_000 {
            let n = min(512, 48_000 - rendered)
            out.withUnsafeMutableBufferPointer { rs.render(into: $0.baseAddress!, frames: n, ratio: 44_100.0 / 48_000.0, source: rb) }
            for i in 0..<n { all.append(out[2 * i]) }
            rendered += n
        }
        // Rising crossings with hysteresis (±0.05 on a ±1 tone): the filter's tiny ringing at
        // the abrupt start of the signal is not a crossing.
        var crossings = 0
        var below = false
        for v in all {
            if v < -0.05 { below = true } else if v > 0.05, below { crossings += 1; below = false }
        }
        XCTAssertTrue((999...1_001).contains(crossings), "crossings \(crossings)")
    }

    // MARK: - Quality (48 kHz in → 44.1 kHz out, the JBL case)

    /// Resamples 2 s of a sine and returns the last second of the left channel.
    private func resample(freq: Double, amplitude: Float = 0.5,
                          inRate: Double = 48_000, outRate: Double = 44_100) -> [Double] {
        let rb = StereoRingBuffer(minimumCapacityFrames: 1 << 18)
        let rs = SincResampler(maxOutputFrames: 512, nominalRatio: inRate / outRate)
        var chunk = [Float](repeating: 0, count: 512 * 2)
        var out = [Float](repeating: 0, count: 512 * 2)
        var n = 0
        var left: [Double] = []
        while left.count < Int(outRate * 2) {
            while rb.availableFrames < 4_096 {
                for i in 0..<512 {
                    let s = amplitude * Float(sin(2 * Double.pi * freq * Double(n) / inRate))
                    chunk[2 * i] = s; chunk[2 * i + 1] = s
                    n += 1
                }
                write(rb, chunk)
            }
            out.withUnsafeMutableBufferPointer {
                rs.render(into: $0.baseAddress!, frames: 512, ratio: inRate / outRate, source: rb)
            }
            for i in 0..<512 { left.append(Double(out[2 * i])) }
        }
        return Array(left.suffix(Int(outRate)))
    }

    /// Signal-to-(noise + distortion) in dB: least-squares fit of a sine at `freq`.
    private func snr(_ y: [Double], freq: Double, rate: Double) -> Double {
        var s = 0.0, c = 0.0, ss = 0.0, cc = 0.0, sc = 0.0
        for (i, v) in y.enumerated() {
            let t = 2 * Double.pi * freq * Double(i) / rate
            s += v * sin(t); c += v * cos(t); ss += sin(t) * sin(t); cc += cos(t) * cos(t); sc += sin(t) * cos(t)
        }
        let det = ss * cc - sc * sc, a = (s * cc - c * sc) / det, b = (c * ss - s * sc) / det
        var signal = 0.0, residual = 0.0
        for (i, v) in y.enumerated() {
            let t = 2 * Double.pi * freq * Double(i) / rate
            let f = a * sin(t) + b * cos(t)
            signal += f * f; residual += (v - f) * (v - f)
        }
        return 10 * log10(signal / max(residual, 1e-30))
    }

    func testCleanAcrossTheAudioBand() {
        for freq in [1_000.0, 5_000, 10_000, 15_000] {
            let value = snr(resample(freq: freq), freq: freq, rate: 44_100)
            XCTAssertGreaterThan(value, 80, "\(Int(freq)) Hz: \(value) dB")
        }
    }

    /// A 23 kHz tone can't exist at 44.1 kHz: it must be filtered out, not folded back
    /// as an audible 21.1 kHz alias.
    func testRejectsContentAboveOutputNyquist() {
        let y = resample(freq: 23_000)
        let rms = sqrt(y.reduce(0) { $0 + $1 * $1 } / Double(y.count))
        let db = 20 * log10(max(rms / (0.5 / sqrt(2)), 1e-12))
        XCTAssertLessThan(db, -60, "alias at \(db) dB")
    }
}
