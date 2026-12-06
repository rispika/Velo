import Darwin
import Foundation
import VeloAtomics

/// Snapshot of runtime performance telemetry for the Diagnostics UI & benchmarks.
public struct TelemetrySnapshot: Sendable, Equatable {
    public let totalTapEvents: UInt64
    public let tapDisableCount: UInt64
    public let droppedIntents: UInt64
    public let avgCallbackMicros: Double
    public let maxCallbackMicros: UInt64
    public let p99BucketMicros: UInt64
    public let thumbnailHits: UInt64
    public let thumbnailMisses: UInt64
    public let thumbnailBytesInCache: UInt64
    public let residentMemoryMB: Double

    public var thumbnailHitRate: Double {
        let total = thumbnailHits + thumbnailMisses
        return total > 0 ? Double(thumbnailHits) / Double(total) : 0
    }
}

/// Lock-free atomic telemetry collector safe to update directly from the dedicated CGEventTap thread.
public final class Telemetry: @unchecked Sendable {
    public static let shared = Telemetry()

    // Histogram buckets (microseconds): <10, <25, <50, <100, <250, <500, <1000, >=1000
    private static let bucketUpperBounds: [UInt64] = [10, 25, 50, 100, 250, 500, 1000, 5000]
    private let buckets: UnsafeMutableBufferPointer<VeloAtomicU64>

    private let totalEvents: UnsafeMutablePointer<VeloAtomicU64>
    private let totalMicros: UnsafeMutablePointer<VeloAtomicU64>
    private let maxMicros: UnsafeMutablePointer<VeloAtomicU64>
    private let tapDisables: UnsafeMutablePointer<VeloAtomicU64>
    private let droppedIntents: UnsafeMutablePointer<VeloAtomicU64>
    private let thumbHits: UnsafeMutablePointer<VeloAtomicU64>
    private let thumbMisses: UnsafeMutablePointer<VeloAtomicU64>
    private let thumbBytes: UnsafeMutablePointer<VeloAtomicU64>

    public init() {
        buckets = .allocate(capacity: Self.bucketUpperBounds.count)
        for i in 0..<Self.bucketUpperBounds.count {
            velo_atomic_u64_init(buckets.baseAddress!.advanced(by: i), 0)
        }
        totalEvents = Self.allocZero()
        totalMicros = Self.allocZero()
        maxMicros = Self.allocZero()
        tapDisables = Self.allocZero()
        droppedIntents = Self.allocZero()
        thumbHits = Self.allocZero()
        thumbMisses = Self.allocZero()
        thumbBytes = Self.allocZero()
    }

    deinit {
        buckets.deallocate()
        totalEvents.deallocate()
        totalMicros.deallocate()
        maxMicros.deallocate()
        tapDisables.deallocate()
        droppedIntents.deallocate()
        thumbHits.deallocate()
        thumbMisses.deallocate()
        thumbBytes.deallocate()
    }

    private static func allocZero() -> UnsafeMutablePointer<VeloAtomicU64> {
        let p = UnsafeMutablePointer<VeloAtomicU64>.allocate(capacity: 1)
        velo_atomic_u64_init(p, 0)
        return p
    }

    @inline(__always)
    public func recordTapCallback(microseconds us: UInt64) {
        _ = velo_atomic_u64_fetch_add_relaxed(totalEvents, 1)
        _ = velo_atomic_u64_fetch_add_relaxed(totalMicros, us)
        let currentMax = velo_atomic_u64_load_relaxed(maxMicros)
        if us > currentMax {
            velo_atomic_u64_store_relaxed(maxMicros, us)
        }
        var idx = Self.bucketUpperBounds.count - 1
        for i in 0..<Self.bucketUpperBounds.count {
            if us <= Self.bucketUpperBounds[i] {
                idx = i
                break
            }
        }
        _ = velo_atomic_u64_fetch_add_relaxed(buckets.baseAddress!.advanced(by: idx), 1)
    }

    @inline(__always)
    public func recordTapDisabled() {
        _ = velo_atomic_u64_fetch_add_relaxed(tapDisables, 1)
    }

    @inline(__always)
    public func recordDroppedIntent() {
        _ = velo_atomic_u64_fetch_add_relaxed(droppedIntents, 1)
    }

    @inline(__always)
    public func recordThumbnailHit() {
        _ = velo_atomic_u64_fetch_add_relaxed(thumbHits, 1)
    }

    @inline(__always)
    public func recordThumbnailMiss() {
        _ = velo_atomic_u64_fetch_add_relaxed(thumbMisses, 1)
    }

    @inline(__always)
    public func setThumbnailCacheBytes(_ bytes: UInt64) {
        velo_atomic_u64_store_relaxed(thumbBytes, bytes)
    }

    public func snapshot() -> TelemetrySnapshot {
        let count = velo_atomic_u64_load_relaxed(totalEvents)
        let sum = velo_atomic_u64_load_relaxed(totalMicros)
        let p99Target = count > 0 ? UInt64(Double(count) * 0.99) : 0
        var cumulative: UInt64 = 0
        var p99: UInt64 = 0
        for i in 0..<Self.bucketUpperBounds.count {
            cumulative += velo_atomic_u64_load_relaxed(buckets.baseAddress!.advanced(by: i))
            if count > 0 && cumulative >= p99Target {
                p99 = Self.bucketUpperBounds[i]
                break
            }
        }
        return TelemetrySnapshot(
            totalTapEvents: count,
            tapDisableCount: velo_atomic_u64_load_relaxed(tapDisables),
            droppedIntents: velo_atomic_u64_load_relaxed(droppedIntents),
            avgCallbackMicros: count > 0 ? Double(sum) / Double(count) : 0,
            maxCallbackMicros: velo_atomic_u64_load_relaxed(maxMicros),
            p99BucketMicros: p99,
            thumbnailHits: velo_atomic_u64_load_relaxed(thumbHits),
            thumbnailMisses: velo_atomic_u64_load_relaxed(thumbMisses),
            thumbnailBytesInCache: velo_atomic_u64_load_relaxed(thumbBytes),
            residentMemoryMB: Self.currentResidentMemoryMB()
        )
    }

    public static func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
