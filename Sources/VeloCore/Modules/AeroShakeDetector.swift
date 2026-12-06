import CoreGraphics
import Foundation

/// Distinguishes genuine window translation (titlebar drag) from window resizing or in-app text selection.
public enum DragKind: Sendable, Equatable {
    case undetermined
    case windowMove
    case windowResize
    case nonWindow
}

public enum DragClassifier {
    /// Classify a drag from the initial window frame vs current sampled window frame.
    /// A real window move changes origin while keeping size constant; a resize changes size.
    public static func classify(
        initialFrame: CGRect,
        currentFrame: CGRect,
        pointerDelta: CGVector,
        moveThreshold: CGFloat = 4
    ) -> DragKind {
        let dw = abs(currentFrame.width - initialFrame.width)
        let dh = abs(currentFrame.height - initialFrame.height)
        if dw > 2 || dh > 2 {
            return .windowResize
        }
        let dx = abs(currentFrame.minX - initialFrame.minX)
        let dy = abs(currentFrame.minY - initialFrame.minY)
        if dx >= moveThreshold || dy >= moveThreshold {
            return .windowMove
        }
        // If pointer moved significantly (>24pt) yet window didn't budge, it's text selection or content drag.
        if hypot(pointerDelta.dx, pointerDelta.dy) > 24 {
            return .nonWindow
        }
        return .undetermined
    }
}

/// Pure, zero-allocation Aero Shake direction-reversal detector.
/// Triggers when a dragged window undergoes rapid horizontal oscillations within `windowSeconds`.
public struct AeroShakeDetector: Sendable {
    public var requiredReversals: Int
    public var minSwingDistance: CGFloat
    public var maxWindowSeconds: TimeInterval
    public var cooldownSeconds: TimeInterval

    private var lastDirection: Int = 0 // -1 left, +1 right, 0 none
    private var anchorX: CGFloat = 0
    private var hasAnchor: Bool = false
    private var reversalTimes: (TimeInterval, TimeInterval, TimeInterval, TimeInterval, TimeInterval, TimeInterval) = (0, 0, 0, 0, 0, 0)
    private var reversalCount: Int = 0
    private var lastTriggerTime: TimeInterval = -.infinity

    public init(
        requiredReversals: Int = 4,
        minSwingDistance: CGFloat = 28,
        maxWindowSeconds: TimeInterval = 0.65,
        cooldownSeconds: TimeInterval = 0.9
    ) {
        self.requiredReversals = max(2, min(6, requiredReversals))
        self.minSwingDistance = minSwingDistance
        self.maxWindowSeconds = maxWindowSeconds
        self.cooldownSeconds = cooldownSeconds
    }

    public mutating func reset() {
        lastDirection = 0
        hasAnchor = false
        reversalCount = 0
    }

    /// Feed a Quartz pointer X coordinate and monotonic timestamp (seconds).
    /// Returns `true` on the exact sample that completes a shake gesture.
    public mutating func record(x: CGFloat, timestamp: TimeInterval) -> Bool {
        if !hasAnchor {
            anchorX = x
            hasAnchor = true
            return false
        }

        let dx = x - anchorX
        let dir: Int
        if dx >= minSwingDistance {
            dir = 1
        } else if dx <= -minSwingDistance {
            dir = -1
        } else {
            return false
        }

        anchorX = x
        if lastDirection != 0 && dir != lastDirection {
            appendReversal(timestamp)
            let validCount = countRecentReversals(now: timestamp)
            if validCount >= requiredReversals && (timestamp - lastTriggerTime) >= cooldownSeconds {
                lastTriggerTime = timestamp
                reversalCount = 0
                lastDirection = dir
                return true
            }
        }
        lastDirection = dir
        return false
    }

    private mutating func appendReversal(_ t: TimeInterval) {
        // Shift fixed 6-slot tuple ring (zero heap allocations).
        reversalTimes.0 = reversalTimes.1
        reversalTimes.1 = reversalTimes.2
        reversalTimes.2 = reversalTimes.3
        reversalTimes.3 = reversalTimes.4
        reversalTimes.4 = reversalTimes.5
        reversalTimes.5 = t
        reversalCount = min(6, reversalCount + 1)
    }

    private func countRecentReversals(now: TimeInterval) -> Int {
        let cutoff = now - maxWindowSeconds
        let arr = (reversalTimes.0, reversalTimes.1, reversalTimes.2, reversalTimes.3, reversalTimes.4, reversalTimes.5)
        var count = 0
        if reversalCount >= 1 && arr.5 >= cutoff { count += 1 }
        if reversalCount >= 2 && arr.4 >= cutoff { count += 1 }
        if reversalCount >= 3 && arr.3 >= cutoff { count += 1 }
        if reversalCount >= 4 && arr.2 >= cutoff { count += 1 }
        if reversalCount >= 5 && arr.1 >= cutoff { count += 1 }
        if reversalCount >= 6 && arr.0 >= cutoff { count += 1 }
        return count
    }
}
