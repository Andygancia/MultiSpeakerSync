import XCTest
@testable import MultiSpeakerCore

final class OutputPipelineTests: XCTestCase {
    /// Deterministically simulates a capture clock (`inRate * skew`) and an output
    /// clock (`outRate`) on a virtual timeline. Before each render, input blocks are
    /// pushed while the producer's virtual time has not passed the consumer's.
    /// `input` receives the input frame index (restarting at 0 on every call);
    /// nil pushes silence without a per-frame call (keeps the 600 s run fast).
    /// `beforeRender` receives the consumer's virtual time in seconds.
    /// Returns the concatenated interleaved output (`channels` per frame) when `collect`.
    @discardableResult
    private func drive(
        _ pipeline: OutputPipeline,
        seconds: Double,
        inRate: Double,
        outRate: Double,
        block: Int = 512,
        skew: Double = 1.0,
        channels: Int = 2,
        collect: Bool = true,
        beforeRender: ((Double) -> Void)? = nil,
        input: ((Int) -> (Float, Float))?
    ) -> [Float] {
        let totalOut = Int(seconds * outRate)
        let producerRate = inRate * skew
        var inBuf = [Float](repeating: 0, count: block * 2)
        var outBuf = [Float](repeating: 0, count: block * channels)
        var result: [Float] = []
        if collect { result.reserveCapacity(totalOut * channels + block * channels) }
        var pushed = 0
        var rendered = 0
        while rendered < totalOut {
            // producer time (pushed / producerRate) <= consumer time (rendered / outRate)
            while Double(pushed) * outRate <= Double(rendered) * producerRate {
                if let input {
                    for i in 0..<block {
                        let (l, r) = input(pushed + i)
                        inBuf[2 * i] = l
                        inBuf[2 * i + 1] = r
                    }
                }
                inBuf.withUnsafeBufferPointer { pipeline.push($0.baseAddress!, frames: block) }
                pushed += block
            }
            beforeRender?(Double(rendered) / outRate)
            outBuf.withUnsafeMutableBufferPointer {
                pipeline.render(into: $0.baseAddress!, frames: block, channels: channels)
            }
            if collect { result.append(contentsOf: outBuf) }
            rendered += block
        }
        return result
    }

    private func firstImpulseFrame(_ out: [Float], channels: Int = 2) -> Int? {
        var f = 0
        while f * channels < out.count {
            if abs(out[f * channels]) > 0.5 { return f }
            f += 1
        }
        return nil
    }

    private func sine(_ hz: Double, rate: Double, amplitude: Float = 1) -> (Int) -> (Float, Float) {
        { i in
            let v = amplitude * Float(sin(2 * Double.pi * hz * Double(i) / rate))
            return (v, v)
        }
    }

    func testDelayShiftsSignalByExactFrames() {
        let impulse: (Int) -> (Float, Float) = { $0 == 0 ? (1, 1) : (0, 0) }
        let a = OutputPipeline(deviceUID: "a", inputSampleRate: 48_000, outputSampleRate: 48_000)
        a.delayMs = 0
        let b = OutputPipeline(deviceUID: "b", inputSampleRate: 48_000, outputSampleRate: 48_000)
        b.delayMs = 250
        let outA = drive(a, seconds: 1, inRate: 48_000, outRate: 48_000, input: impulse)
        let outB = drive(b, seconds: 1, inRate: 48_000, outRate: 48_000, input: impulse)
        guard let ia = firstImpulseFrame(outA), let ib = firstImpulseFrame(outB) else {
            return XCTFail("impulse not found")
        }
        XCTAssertEqual(ib - ia, 12_000, accuracy: 2)
    }

    func testVolumeScales() {
        let p = OutputPipeline(deviceUID: "v", inputSampleRate: 48_000, outputSampleRate: 48_000)
        p.volume = 0.5
        let out = drive(p, seconds: 1.5, inRate: 48_000, outRate: 48_000, input: sine(1_000, rate: 48_000))
        let tail = out.suffix(24_000 * 2)
        let peak = tail.map { abs($0) }.max() ?? 0
        XCTAssertEqual(peak, 0.5, accuracy: 0.01)
    }

    func testMasterMultipliesVolume() {
        let p = OutputPipeline(deviceUID: "mv", inputSampleRate: 48_000, outputSampleRate: 48_000)
        p.volume = 0.5
        p.masterVolume = 0.5
        let out = drive(p, seconds: 1.5, inRate: 48_000, outRate: 48_000, input: sine(1_000, rate: 48_000))
        let peak = out.suffix(24_000 * 2).map { abs($0) }.max() ?? 0
        XCTAssertEqual(peak, 0.25, accuracy: 0.01)
    }

    func testMasterClamps() {
        let p = OutputPipeline(deviceUID: "mc", inputSampleRate: 48_000, outputSampleRate: 48_000)
        XCTAssertEqual(p.masterVolume, 1)
        p.masterVolume = 2
        XCTAssertEqual(p.masterVolume, 1)
        p.masterVolume = -1
        XCTAssertEqual(p.masterVolume, 0)
        p.masterVolume = .nan
        XCTAssertEqual(p.masterVolume, 0)
    }

    func testMutedStaysSilentWhenMasterChanges() {
        let p = OutputPipeline(deviceUID: "mm", inputSampleRate: 48_000, outputSampleRate: 48_000)
        let input = sine(1_000, rate: 48_000)
        p.isMuted = true
        drive(p, seconds: 1, inRate: 48_000, outRate: 48_000, collect: false, input: input)
        p.masterVolume = 0.3
        let out = drive(p, seconds: 0.5, inRate: 48_000, outRate: 48_000, input: input)
        XCTAssertTrue(out.dropFirst(512 * 2).allSatisfy { $0 == 0 })
        // Unmuting ramps up to volume × master, never towards the full gain.
        p.isMuted = false
        let after = drive(p, seconds: 0.5, inRate: 48_000, outRate: 48_000, input: input)
        XCTAssertLessThanOrEqual(after.map { abs($0) }.max() ?? 0, 0.33, "resampler overshoot only, no burst towards full gain")
        XCTAssertEqual(after.suffix(12_000 * 2).map { abs($0) }.max() ?? 0, 0.3, accuracy: 0.01)
    }

    func testMuteSilencesAfterOneBlock() {
        let p = OutputPipeline(deviceUID: "m", inputSampleRate: 48_000, outputSampleRate: 48_000)
        let input = sine(1_000, rate: 48_000)
        drive(p, seconds: 1, inRate: 48_000, outRate: 48_000, collect: false, input: input)
        p.isMuted = true
        let out = drive(p, seconds: 0.5, inRate: 48_000, outRate: 48_000, input: input)
        XCTAssertGreaterThan(out.prefix(512 * 2).map { abs($0) }.max() ?? 0, 0, "ramp, not a hard cut")
        XCTAssertTrue(out.dropFirst(512 * 2).allSatisfy { $0 == 0 })
    }

    func testMonoDeviceGetsDownmix() {
        let p = OutputPipeline(deviceUID: "mono", inputSampleRate: 48_000, outputSampleRate: 48_000)
        let out = drive(p, seconds: 1, inRate: 48_000, outRate: 48_000, channels: 1) { _ in (1, 0) }
        for v in out.suffix(1_000) { XCTAssertEqual(v, 0.5, accuracy: 1e-4) }
    }

    func testFourChannelDeviceGetsLRThenSilence() {
        let p = OutputPipeline(deviceUID: "quad", inputSampleRate: 48_000, outputSampleRate: 48_000)
        let out = drive(p, seconds: 1, inRate: 48_000, outRate: 48_000, channels: 4) { _ in (1, 0.5) }
        let frames = out.count / 4
        for f in (frames - 1_000)..<frames {
            XCTAssertEqual(out[4 * f], 1, accuracy: 1e-4)
            XCTAssertEqual(out[4 * f + 1], 0.5, accuracy: 1e-4)
            XCTAssertEqual(out[4 * f + 2], 0)
            XCTAssertEqual(out[4 * f + 3], 0)
        }
    }

    func testDifferentRatesKeepPitch() {
        let p = OutputPipeline(deviceUID: "sr", inputSampleRate: 44_100, outputSampleRate: 48_000)
        let out = drive(p, seconds: 2, inRate: 44_100, outRate: 48_000, input: sine(1_000, rate: 44_100))
        let frames = out.count / 2
        var crossings = 0
        for f in (frames - 48_000 + 1)..<frames where out[2 * (f - 1)] < 0 && out[2 * f] >= 0 {
            crossings += 1
        }
        XCTAssertEqual(crossings, 1_000, accuracy: 2)
    }

    func testDelayChangeWhileRunningConverges() {
        let p = OutputPipeline(deviceUID: "d", inputSampleRate: 48_000, outputSampleRate: 48_000)
        let input = sine(440, rate: 48_000, amplitude: 0.5)
        drive(p, seconds: 2, inRate: 48_000, outRate: 48_000, collect: false, input: input)
        p.delayMs = 2_000
        drive(p, seconds: 3, inRate: 48_000, outRate: 48_000, collect: false, input: input)
        XCTAssertEqual(p.fillMs, 2_060, accuracy: 20)
        p.delayMs = 0
        drive(p, seconds: 3, inRate: 48_000, outRate: 48_000, collect: false, input: input)
        XCTAssertEqual(p.fillMs, 60, accuracy: 20)
    }

    func testClockSkewStaysLocked() {
        let p = OutputPipeline(deviceUID: "skew", inputSampleRate: 48_000, outputSampleRate: 48_000)
        var maxDeviationMs = 0.0
        var underrunsAt30: Int?
        drive(p, seconds: 600, inRate: 48_000, outRate: 48_000, skew: 1.001, collect: false,
              beforeRender: { t in
                  guard t >= 30 else { return }
                  if underrunsAt30 == nil { underrunsAt30 = p.underrunCount }
                  maxDeviationMs = max(maxDeviationMs, abs(p.fillMs - 60))
              },
              input: nil)
        XCTAssertLessThan(maxDeviationMs, 10)
        XCTAssertEqual(p.underrunCount, underrunsAt30)
    }

    func testMutedBeforeStartNeverEmitsAudio() {
        let muted = OutputPipeline(deviceUID: "mb", inputSampleRate: 48_000, outputSampleRate: 48_000)
        muted.isMuted = true
        let outMuted = drive(muted, seconds: 1, inRate: 48_000, outRate: 48_000, input: sine(1_000, rate: 48_000))
        XCTAssertTrue(outMuted.allSatisfy { $0 == 0 })

        let half = OutputPipeline(deviceUID: "hb", inputSampleRate: 48_000, outputSampleRate: 48_000)
        half.volume = 0.5
        let outHalf = drive(half, seconds: 1, inRate: 48_000, outRate: 48_000, input: sine(1_000, rate: 48_000))
        XCTAssertLessThanOrEqual(outHalf.map { abs($0) }.max() ?? 0, 0.5 + 1e-3)
    }

    func testPeakMeterReportsAndResets() {
        let p = OutputPipeline(deviceUID: "pk", inputSampleRate: 48_000, outputSampleRate: 48_000)
        // 0.1 s of 1 kHz peaking at 0.8 under a smooth (Hann) envelope: a band-limited signal.
        // A one-sample spike or an abrupt burst is not, and the anti-aliasing filter rightly
        // smooths or rings on it.
        drive(p, seconds: 1, inRate: 48_000, outRate: 48_000, collect: false) { i in
            guard (1_000..<5_800).contains(i) else { return (0, 0) }
            let envelope = 0.5 - 0.5 * cos(2 * Double.pi * Double(i - 1_000) / 4_800)
            let s = 0.8 * Float(envelope * sin(2 * Double.pi * 1_000 * Double(i) / 48_000 + Double.pi / 2))
            return (s, s)
        }
        XCTAssertEqual(p.readPeak(), 0.8, accuracy: 0.01)
        drive(p, seconds: 1, inRate: 48_000, outRate: 48_000, collect: false) { _ in (0, 0) }
        XCTAssertEqual(p.readPeak(), 0)
    }
}
