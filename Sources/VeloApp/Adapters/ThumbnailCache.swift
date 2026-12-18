import Cocoa
import CoreGraphics
import ScreenCaptureKit
import VeloCore

/// Shared GPU-accelerated window thumbnail cache backed by macOS 14+ ScreenCaptureKit.
/// - Single-flight shared `SCShareableContent` refresh task (concurrent callers await the same task)
/// - Strict 2-concurrent-capture cap verified at capture admission (never exceeded across `await`)
/// - Strict 8 MiB decoded byte LRU budget + `purgeGeneration` fencing against stale late completions
/// - Graceful app-icon fallback when Screen Recording permission is not granted
@MainActor
public final class ThumbnailCache {
    public static let shared = ThumbnailCache()

    private struct CacheKey: Hashable {
        let cgWindowID: CGWindowID
        let widthBucket: Int
        let heightBucket: Int
    }

    private struct Entry {
        let image: NSImage
        let bytes: Int
        let capturedAt: TimeInterval
        var predicted: Bool
    }

    public private(set) var prewarmHits = 0
    public private(set) var prewarmCaptures = 0

    private let maxCacheBytes: Int = 8 * 1024 * 1024 // 8 MiB decoded budget
    private let maxInFlight: Int = 2
    private let freshTTL: TimeInterval = 4.0

    private var entries: [CacheKey: Entry] = [:]
    private var lruKeys: [CacheKey] = []
    private var totalBytes: Int = 0
    private var inFlightCount: Int = 0
    private var purgeGeneration: UInt64 = 0

    private var cachedShareableWindows: [CGWindowID: SCWindow] = [:]
    private var lastContentRefresh: TimeInterval = 0
    private var activeRefreshTask: Task<Void, Never>?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    private init() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            Task { @MainActor in self?.purgeAll() }
        }
        src.resume()
        self.memoryPressureSource = src
    }

    public var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    public func purgeAll() {
        purgeGeneration &+= 1
        lastContentRefresh = 0
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        entries.removeAll()
        lruKeys.removeAll()
        totalBytes = 0
        cachedShareableWindows.removeAll()
        Telemetry.shared.setThumbnailCacheBytes(0)
    }

    /// Synchronous warm lookup for instant preview rendering. Returns `(image, isFresh)`.
    public func cachedThumbnail(for cgWindowID: CGWindowID, targetSize: CGSize, dock: Bool = false) -> NSImage? {
        let key = bucketKey(cgWindowID: cgWindowID, size: targetSize)
        guard let entry = entries[key] else { return nil }
        if dock && entry.predicted && isWarmEntryFresh(for: cgWindowID, targetSize: targetSize) {
            entries[key]?.predicted = false
            prewarmHits += 1
        }
        touchLRU(key)
        Telemetry.shared.recordThumbnailHit()
        return entry.image
    }

    public func isWarmEntryFresh(for cgWindowID: CGWindowID, targetSize: CGSize) -> Bool {
        let key = bucketKey(cgWindowID: cgWindowID, size: targetSize)
        guard let entry = entries[key] else { return false }
        return (ProcessInfo.processInfo.systemUptime - entry.capturedAt) < freshTTL
    }

    /// Fetch or capture a thumbnail for `descriptor` at `targetSize` (in points), with graceful app-icon fallback.
    public func thumbnail(
        for descriptor: WindowDescriptor,
        targetSize: CGSize = CGSize(width: 240, height: 150),
        scale: CGFloat = 2.0,
        fallbackIcon: NSImage? = nil,
        prewarm: Bool = false
    ) async -> NSImage {
        let fallbackIcon = fallbackIcon ?? appIcon(for: descriptor.owner.pid)
        guard !SafeModeController.shared.protects(descriptor), let cgID = descriptor.cgID, cgID != 0 else { return fallbackIcon }

        let key = bucketKey(cgWindowID: cgID, size: targetSize)
        let now = ProcessInfo.processInfo.systemUptime
        if let entry = entries[key], (now - entry.capturedAt) < freshTTL {
            touchLRU(key)
            Telemetry.shared.recordThumbnailHit()
            return entry.image
        }

        Telemetry.shared.recordThumbnailMiss()
        guard hasScreenRecordingPermission else {
            return entries[key]?.image ?? fallbackIcon
        }

        let startPurgeGen = purgeGeneration
        await refreshShareableContent(force: false)
        // If a newly created window is missing from the cached map, force one coalesced refresh.
        if cachedShareableWindows[cgID] == nil {
            await refreshShareableContent(force: true)
        }
        guard !Task.isCancelled, purgeGeneration == startPurgeGen,
              let scWindow = cachedShareableWindows[cgID] else {
            return entries[key]?.image ?? fallbackIcon
        }

        // Strict concurrency admission check AFTER all awaits so we never exceed maxInFlight!
        guard inFlightCount < (prewarm ? 1 : maxInFlight) else {
            return entries[key]?.image ?? fallbackIcon
        }
        inFlightCount += 1
        defer { inFlightCount = max(0, inFlightCount - 1) }

        let pxW = max(64, Int((targetSize.width * scale).rounded()))
        let pxH = max(48, Int((targetSize.height * scale).rounded()))
        let windowBox = ShareableWindowBox(window: scWindow)

        do {
            let cgImage = try await Self.captureWindowImage(windowBox, width: pxW, height: pxH)
            let bytes = cgImage.bytesPerRow * cgImage.height
            let nsImage = NSImage(cgImage: cgImage, size: targetSize)
            // Discard late completion if a memory-pressure purge occurred while capturing.
            if !Task.isCancelled && purgeGeneration == startPurgeGen {
                if prewarm { prewarmCaptures += 1 }
                store(predicted: prewarm, image: nsImage, bytes: bytes, for: key, now: ProcessInfo.processInfo.systemUptime)
            }
            return purgeGeneration == startPurgeGen ? nsImage : fallbackIcon
        } catch {
            return entries[key]?.image ?? fallbackIcon
        }
    }

    private struct ShareableWindowBox: @unchecked Sendable {
        let window: SCWindow
    }

    /// Creates `SCContentFilter` / `SCStreamConfiguration` and invokes
    /// `SCScreenshotManager.captureImage` inside a nonisolated context so
    /// non-Sendable ScreenCaptureKit objects never cross an actor boundary on
    /// macOS 15 SDK toolchains.
    private nonisolated static func captureWindowImage(
        _ box: ShareableWindowBox,
        width: Int,
        height: Int
    ) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: box.window)
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.scalesToFit = true
        cfg.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    public func appIcon(for pid: pid_t) -> NSImage {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
            return icon
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private func refreshShareableContent(force: Bool) async {
        if let existing = activeRefreshTask {
            await existing.value
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || (now - lastContentRefresh) >= 2.0 else { return }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.activeRefreshTask = nil } }
            do {
                let snapshot = try await Self.fetchShareableWindows()
                guard !Task.isCancelled else { return }
                self.cachedShareableWindows = snapshot.windows
                self.lastContentRefresh = ProcessInfo.processInfo.systemUptime
            } catch {
                // Keep existing map on transient ScreenCaptureKit error.
            }
        }
        activeRefreshTask = task
        await task.value
    }

    private struct ShareableWindowsBox: @unchecked Sendable {
        let windows: [CGWindowID: SCWindow]
    }

    /// Runs `SCShareableContent` enumeration in a nonisolated context so the
    /// result never crosses an actor boundary on older macOS 15 SDK toolchains
    /// where `SCShareableContent` is not yet marked `Sendable`.
    private nonisolated static func fetchShareableWindows() async throws -> ShareableWindowsBox {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        var map: [CGWindowID: SCWindow] = [:]
        map.reserveCapacity(content.windows.count)
        for win in content.windows {
            map[win.windowID] = win
        }
        return ShareableWindowsBox(windows: map)
    }

    private func bucketKey(cgWindowID: CGWindowID, size: CGSize) -> CacheKey {
        let wb = max(64, ((Int(size.width) + 31) / 32) * 32)
        let hb = max(48, ((Int(size.height) + 31) / 32) * 32)
        return CacheKey(cgWindowID: cgWindowID, widthBucket: wb, heightBucket: hb)
    }

    private func store(predicted: Bool, image: NSImage, bytes: Int, for key: CacheKey, now: TimeInterval) {
        if let old = entries[key] {
            totalBytes -= old.bytes
        }
        entries[key] = Entry(image: image, bytes: bytes, capturedAt: now, predicted: predicted)
        totalBytes += bytes
        touchLRU(key)

        while totalBytes > maxCacheBytes, let victim = lruKeys.first {
            lruKeys.removeFirst()
            if let removed = entries.removeValue(forKey: victim) {
                totalBytes -= removed.bytes
            }
        }
        Telemetry.shared.setThumbnailCacheBytes(UInt64(max(0, totalBytes)))
    }

    private func touchLRU(_ key: CacheKey) {
        lruKeys.removeAll { $0 == key }
        lruKeys.append(key)
    }
}
