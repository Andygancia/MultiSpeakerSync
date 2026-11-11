import XCTest
@testable import MultiSpeakerCore

final class StereoRingBufferTests: XCTestCase {
    /// Stereo interleaved frames with L = start + i, R = -(start + i).
    private func ramp(_ n: Int, start: Int = 0) -> [Float] {
        var out = [Float](repeating: 0, count: n * 2)
        for i in 0..<n {
            out[2 * i] = Float(start + i)
            out[2 * i + 1] = -Float(start + i)
        }
        return out
    }

    private func write(_ rb: StereoRingBuffer, _ samples: [Float]) -> Int {
        samples.withUnsafeBufferPointer { rb.write($0.baseAddress!, frames: samples.count / 2) }
    }

    private func read(_ rb: StereoRingBuffer, frames: Int) -> (count: Int, data: [Float]) {
        var dst = [Float](repeating: 99, count: frames * 2)
        let n = dst.withUnsafeMutableBufferPointer { rb.read(into: $0.baseAddress!, frames: frames) }
        return (n, dst)
    }

    func testCapacityRoundsUpToPowerOfTwo() {
        XCTAssertEqual(StereoRingBuffer(minimumCapacityFrames: 1_000).capacityFrames, 1_024)
    }

    func testRoundTrip() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 512)
        let src = ramp(300)
        XCTAssertEqual(write(rb, src), 300)
        XCTAssertEqual(rb.availableFrames, 300)
        let r = read(rb, frames: 300)
        XCTAssertEqual(r.count, 300)
        XCTAssertEqual(r.data, src)
        XCTAssertEqual(rb.availableFrames, 0)
        XCTAssertEqual(rb.freeFrames, rb.capacityFrames)
    }

    func testWrapAround() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 8)
        XCTAssertEqual(rb.capacityFrames, 8)
        _ = write(rb, ramp(6))
        _ = read(rb, frames: 6)
        let src = ramp(6, start: 6)
        XCTAssertEqual(write(rb, src), 6)
        let r = read(rb, frames: 6)
        XCTAssertEqual(r.count, 6)
        XCTAssertEqual(r.data, src)
    }

    func testOverflowDropsExcessAndCounts() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 8)
        XCTAssertEqual(write(rb, ramp(10)), 8)
        XCTAssertEqual(rb.overrunCount, 1)
        XCTAssertEqual(rb.availableFrames, 8)
        // Oldest frames are kept, excess is dropped.
        XCTAssertEqual(read(rb, frames: 8).data, ramp(8))
    }

    func testUnderrunZeroFillsAndCounts() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 8)
        _ = write(rb, ramp(3))
        let r = read(rb, frames: 5)
        XCTAssertEqual(r.count, 3)
        XCTAssertEqual(Array(r.data[0..<6]), ramp(3))
        XCTAssertEqual(Array(r.data[6..<10]), [0, 0, 0, 0])
        XCTAssertEqual(rb.underrunCount, 1)
    }

    func testDiscardSkipsOldestFrames() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 16)
        _ = write(rb, ramp(10))
        XCTAssertEqual(rb.discard(frames: 4), 4)
        XCTAssertEqual(rb.availableFrames, 6)
        XCTAssertEqual(read(rb, frames: 1).data[0], 4)
        XCTAssertEqual(rb.discard(frames: 100), 5)
        XCTAssertEqual(rb.underrunCount, 0)
    }

    func testResetClearsState() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 4)
        _ = write(rb, ramp(6))
        _ = read(rb, frames: 8)
        rb.reset()
        XCTAssertEqual(rb.availableFrames, 0)
        XCTAssertEqual(rb.overrunCount, 0)
        XCTAssertEqual(rb.underrunCount, 0)
    }

    func testConcurrentProducerConsumerPreservesOrder() {
        let rb = StereoRingBuffer(minimumCapacityFrames: 8_192)
        let total = 1_000_000
        let wBlock = 512
        let rBlock = 480
        let done = DispatchGroup()

        done.enter()
        let producer = Thread {
            var next = 0
            var buf = [Float](repeating: 0, count: wBlock * 2)
            while next < total {
                let n = min(wBlock, total - next)
                if rb.freeFrames < n { usleep(50); continue }
                for i in 0..<n {
                    buf[2 * i] = Float(next + i)
                    buf[2 * i + 1] = -Float(next + i)
                }
                let w = buf.withUnsafeBufferPointer { rb.write($0.baseAddress!, frames: n) }
                precondition(w == n)
                next += n
            }
            done.leave()
        }

        var framesRead = 0
        var discontinuities = 0
        done.enter()
        let consumer = Thread {
            var expected: Float = 0
            var buf = [Float](repeating: 0, count: rBlock * 2)
            let deadline = Date().addingTimeInterval(8)
            while framesRead < total && Date() < deadline {
                let avail = rb.availableFrames
                let n = min(rBlock, total - framesRead)
                if avail < n { usleep(50); continue }
                let got = buf.withUnsafeMutableBufferPointer { rb.read(into: $0.baseAddress!, frames: n) }
                for i in 0..<got {
                    if buf[2 * i] != expected || buf[2 * i + 1] != -expected { discontinuities += 1 }
                    expected += 1
                }
                framesRead += got
            }
            done.leave()
        }

        producer.start()
        consumer.start()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(framesRead, total)
        XCTAssertEqual(discontinuities, 0)
        XCTAssertEqual(rb.overrunCount, 0)
        XCTAssertEqual(rb.underrunCount, 0)
    }
}
