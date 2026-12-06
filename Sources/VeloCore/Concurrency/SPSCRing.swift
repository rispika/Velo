import Foundation
import VeloAtomics

/// Lock-free, fixed-capacity Single-Producer Single-Consumer ring buffer using C11 acquire/release atomics.
/// Designed for zero-allocation, zero-lock hot-path handoff between the dedicated CGEventTap thread and MainActor.
public final class SPSCRingBuffer<Element: Sendable>: @unchecked Sendable {
    private let capacityMask: UInt64
    private let storage: UnsafeMutableBufferPointer<Element?>
    private var head: UnsafeMutablePointer<VeloAtomicU64>
    private var tail: UnsafeMutablePointer<VeloAtomicU64>

    public let capacity: Int

    /// `capacity` is rounded up to a power of two (minimum 8).
    public init(capacity: Int = 256) {
        var pow2 = 8
        while pow2 < capacity { pow2 <<= 1 }
        self.capacity = pow2
        self.capacityMask = UInt64(pow2 - 1)
        self.storage = UnsafeMutableBufferPointer<Element?>.allocate(capacity: pow2)
        self.storage.initialize(repeating: nil)
        self.head = .allocate(capacity: 1)
        self.tail = .allocate(capacity: 1)
        velo_atomic_u64_init(self.head, 0)
        velo_atomic_u64_init(self.tail, 0)
    }

    deinit {
        storage.deinitialize()
        storage.deallocate()
        head.deallocate()
        tail.deallocate()
    }

    /// Producer-only: returns `false` if full (caller never blocks).
    @discardableResult
    @inline(__always)
    public func push(_ value: Element) -> Bool {
        let t = velo_atomic_u64_load_relaxed(tail)
        let h = velo_atomic_u64_load_acquire(head)
        if t &- h >= UInt64(capacity) {
            return false
        }
        storage[Int(t & capacityMask)] = value
        velo_atomic_u64_store_release(tail, t &+ 1)
        return true
    }

    /// Producer-only: check remaining free slots (used to reserve terminal events before claiming input).
    @inline(__always)
    public var availableSpace: Int {
        let t = velo_atomic_u64_load_relaxed(tail)
        let h = velo_atomic_u64_load_acquire(head)
        return max(0, capacity - Int(t &- h))
    }

    /// Consumer-only: returns `nil` if empty.
    @inline(__always)
    public func pop() -> Element? {
        let h = velo_atomic_u64_load_relaxed(head)
        let t = velo_atomic_u64_load_acquire(tail)
        if h == t { return nil }
        let idx = Int(h & capacityMask)
        let val = storage[idx]
        storage[idx] = nil
        velo_atomic_u64_store_release(head, h &+ 1)
        return val
    }

    /// Consumer-only: drain up to `limit` items; returns `true` if more remain queued.
    @discardableResult
    @inline(__always)
    public func drain(limit: Int = Int.max, _ body: (Element) -> Void) -> Bool {
        var count = 0
        while count < limit, let item = pop() {
            body(item)
            count += 1
        }
        let h = velo_atomic_u64_load_relaxed(head)
        let t = velo_atomic_u64_load_acquire(tail)
        return h != t
    }
}

/// Provably race-free, wait-free single-producer / single-consumer triple buffer using atomic exchange
/// (C11 `memory_order_acq_rel`).
/// Invariant: `backIndex` (writer), `frontIndex` (reader), and `sharedState & 0x3` (middle slot)
/// are ALWAYS three mutually disjoint indices in `{0, 1, 2}`.
/// Therefore writer and reader NEVER access the same slot concurrently — 100% safe for Swift ARC / COW types!
public final class TripleBuffer<Value: Sendable>: @unchecked Sendable {
    private static var dirtyBit: UInt64 { 0x80 }
    private static var indexMask: UInt64 { 0x03 }

    private let slots: UnsafeMutableBufferPointer<Value>
    /// Shared middle slot index in bits [0..1] + dirty flag in bit 7.
    private let sharedState: UnsafeMutablePointer<VeloAtomicU64>
    /// Exclusively owned by writer thread.
    private var backIndex: Int = 0
    /// Exclusively owned by reader thread.
    private var frontIndex: Int = 2

    public init(initial: Value) {
        self.slots = .allocate(capacity: 3)
        self.slots.initialize(repeating: initial)
        self.sharedState = .allocate(capacity: 1)
        // Middle slot starts at index 1, not dirty.
        velo_atomic_u64_init(self.sharedState, 1)
    }

    deinit {
        slots.deinitialize()
        slots.deallocate()
        sharedState.deallocate()
    }

    /// Producer-only: writes exclusively into `backIndex` and atomically swaps ownership with the middle slot.
    @inline(__always)
    public func publish(_ value: Value) {
        slots[backIndex] = value
        let prev = velo_atomic_u64_exchange_acq_rel(sharedState, UInt64(backIndex) | Self.dirtyBit)
        backIndex = Int(prev & Self.indexMask)
    }

    /// Consumer-only: if writer published a fresher slot, atomically swaps `frontIndex` with middle slot,
    /// then reads exclusively from `frontIndex`. Zero race window with writer.
    @inline(__always)
    public func readLatest() -> Value {
        let cur = velo_atomic_u64_load_relaxed(sharedState)
        if (cur & Self.dirtyBit) != 0 {
            let prev = velo_atomic_u64_exchange_acq_rel(sharedState, UInt64(frontIndex))
            frontIndex = Int(prev & Self.indexMask)
        }
        return slots[frontIndex]
    }
}
