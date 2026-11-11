import RTAtomics

/// Lock-free 64-bit integer cell, safe to use from real-time threads.
public final class RTAtomicInt: @unchecked Sendable {
    private let cell: UnsafeMutablePointer<rt_atomic_i64>

    public init(_ v: Int = 0) {
        cell = UnsafeMutablePointer<rt_atomic_i64>.allocate(capacity: 1)
        cell.initialize(to: rt_atomic_i64())
        rt_i64_store(cell, Int64(v))
    }
    deinit {
        cell.deinitialize(count: 1)
        cell.deallocate()
    }

    public func load() -> Int { Int(rt_i64_load(cell)) }
    public func store(_ v: Int) { rt_i64_store(cell, Int64(v)) }
    /// Returns the previous value.
    @discardableResult
    public func add(_ d: Int) -> Int { Int(rt_i64_add(cell, Int64(d))) }
    @discardableResult
    public func exchange(_ v: Int) -> Int { Int(rt_i64_exchange(cell, Int64(v))) }
}

/// Lock-free Float cell (bit pattern stored in a u32).
public final class RTAtomicFloat: @unchecked Sendable {
    private let cell: UnsafeMutablePointer<rt_atomic_u32>

    public init(_ v: Float = 0) {
        cell = UnsafeMutablePointer<rt_atomic_u32>.allocate(capacity: 1)
        cell.initialize(to: rt_atomic_u32())
        rt_u32_store(cell, v.bitPattern)
    }
    deinit {
        cell.deinitialize(count: 1)
        cell.deallocate()
    }

    public func load() -> Float { Float(bitPattern: rt_u32_load(cell)) }
    public func store(_ v: Float) { rt_u32_store(cell, v.bitPattern) }
    @discardableResult
    public func exchange(_ v: Float) -> Float {
        Float(bitPattern: rt_u32_exchange(cell, v.bitPattern))
    }
}

/// Lock-free Bool cell.
public final class RTAtomicBool: @unchecked Sendable {
    private let cell: UnsafeMutablePointer<rt_atomic_u32>

    public init(_ v: Bool = false) {
        cell = UnsafeMutablePointer<rt_atomic_u32>.allocate(capacity: 1)
        cell.initialize(to: rt_atomic_u32())
        rt_u32_store(cell, v ? 1 : 0)
    }
    deinit {
        cell.deinitialize(count: 1)
        cell.deallocate()
    }

    public func load() -> Bool { rt_u32_load(cell) != 0 }
    public func store(_ v: Bool) { rt_u32_store(cell, v ? 1 : 0) }
}
