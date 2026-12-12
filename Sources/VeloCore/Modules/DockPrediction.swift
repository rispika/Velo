import Foundation

public struct DockPrediction: Sendable {
    public enum Decision: Equatable, Sendable { case cancel, keep, warm(CGPoint) }
    private var previous: CoalescedMotion?
    private var lastAttempt = -Double.infinity
    public init() {}

    public mutating func sample(_ motion: CoalescedMotion, on screen: DisplayInfo) -> Decision {
        defer { previous = motion.isDragging ? nil : motion }
        let p = motion.location, bounds = screen.bounds
        guard !motion.isDragging, let old = previous, bounds.contains(old.location) else { return .cancel }
        let dt = motion.timestamp - old.timestamp
        guard dt > 0, dt < 0.12 else { return .cancel }
        let vx = (p.x - old.location.x) / dt, vy = (p.y - old.location.y) / dt
        let speed: CGFloat, distance: CGFloat
        switch screen.dockEdge {
        case .left: speed = -vx; distance = p.x - bounds.minX
        case .right: speed = vx; distance = bounds.maxX - p.x
        case .bottom, .unknown: speed = vy; distance = bounds.maxY - p.y
        }
        if distance < 54 && speed >= -100 { return .keep }
        guard speed >= 650, distance <= 320 else { return .cancel }
        let eta = (distance - 26) / speed
        let hit = CGPoint(x: p.x + vx * eta, y: p.y + vy * eta)
        guard eta <= 0.16, bounds.contains(hit) else { return .cancel }
        guard motion.timestamp - lastAttempt >= 0.3 else { return .keep }
        lastAttempt = motion.timestamp
        return .warm(hit)
    }
}
