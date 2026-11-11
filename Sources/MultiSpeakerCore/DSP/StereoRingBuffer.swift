import Foundation

/// Lock-free single-producer / single-consumer ring buffer of interleaved
/// stereo Float32 frames.
///
/// Threading contract:
/// - `write` and `overrunCount` updates: producer thread only.
/// - `read`, `discard` and `underrunCount` updates: consumer thread only.
/// - `availableFrames`, `freeFrames` and the counters may be read from any thread
///   (the value is a snapshot).
/// - `reset()` only while both threads are stopped.
///
/// Indices are monotonic counters masked with `capacity - 1`. The producer
/// publishes `writeIndex` (release) after copying samples; the consumer
/// publishes `readIndex` (release) after copying out.
/// No allocation, locks or Swift containers on the real-time paths.
public final class StereoRingBuffer: @unchecked Sendable {
    public static let channels = 2

    public let capacityFrames: Int

    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let writeIndex = RTAtomicInt(0)
    private let readIndex = RTAtomicInt(0)
    private let overruns = RTAtomicInt(0)
    private let underruns = RTAtomicInt(0)

    /// Capacity is the smallest power of two >= `minimumCapacityFrames` (at least 2).
    public init(minimumCapacityFrames: Int) {
        var cap = 2
        while cap < minimumCapacityFrames { cap <<= 1 }
        capacityFrames = cap
        mask = cap - 1
        let count = cap * Self.channels
        storage = UnsafeMutablePointer<Float>.allocate(capacity: count)
        storage.initialize(repeating: 0, count: count)
    }

    deinit {
        storage.deallocate()
    }

    /// Frames currently readable.
    public var availableFrames: Int {
        // Load read first: it never exceeds write, so the difference stays >= 0.
        let r = readIndex.load()
        let w = writeIndex.load()
        return w - r
    }

    /// Frames currently writable.
    public var freeFrames: Int { capacityFrames - availableFrames }

    public var overrunCount: Int { overruns.load() }
    public var underrunCount: Int { underruns.load() }

    /// Producer side. Copies as many frames as fit and drops the excess
    /// (counting one overrun). Returns the number of frames written.
    @discardableResult
    public func write(_ src: UnsafePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let w = writeIndex.load()
        let r = readIndex.load()
        let free = capacityFrames - (w - r)
        let n = min(frames, free)
        if n < frames { overruns.add(1) }
        if n > 0 {
            let start = w & mask
            let first = min(n, capacityFrames - start)
            let ch = Self.channels
            (storage + start * ch).update(from: src, count: first * ch)
            if n > first {
                storage.update(from: src + first * ch, count: (n - first) * ch)
            }
            writeIndex.store(w + n)
        }
        return n
    }

    /// Consumer side. Reads up to `frames`; zero-fills the missing tail
    /// (counting one underrun). Returns the number of frames actually read.
    @discardableResult
    public func read(into dst: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let r = readIndex.load()
        let w = writeIndex.load()
        let n = min(frames, w - r)
        let ch = Self.channels
        if n > 0 {
            let start = r & mask
            let first = min(n, capacityFrames - start)
            dst.update(from: storage + start * ch, count: first * ch)
            if n > first {
                (dst + first * ch).update(from: storage, count: (n - first) * ch)
            }
            readIndex.store(r + n)
        }
        if n < frames {
            (dst + n * ch).update(repeating: 0, count: (frames - n) * ch)
            underruns.add(1)
        }
        return n
    }

    /// Consumer side. Drops up to `frames` of the oldest readable frames
    /// (never more than are available). Not counted as underrun.
    @discardableResult
    public func discard(frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let r = readIndex.load()
        let n = min(frames, writeIndex.load() - r)
        if n > 0 { readIndex.store(r + n) }
        return n
    }

    /// Clears indices, counters and storage. Call only with both threads stopped.
    public func reset() {
        writeIndex.store(0)
        readIndex.store(0)
        overruns.store(0)
        underruns.store(0)
        storage.update(repeating: 0, count: capacityFrames * Self.channels)
    }
}
