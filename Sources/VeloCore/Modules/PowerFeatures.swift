import Foundation

public enum DragChord: String, Codable, Sendable, CaseIterable {
    case controlOption = "⌃⌥", controlOptionShift = "⌃⌥⇧", commandOption = "⌘⌥"
    case commandShift = "⌘⇧", controlCommand = "⌃⌘", controlShift = "⌃⇧"

    public var modifiers: InputModifiers {
        switch self {
        case .controlOption: [.control, .option]
        case .controlOptionShift: [.control, .option, .shift]
        case .commandOption: [.command, .option]
        case .commandShift: [.command, .shift]
        case .controlCommand: [.control, .command]
        case .controlShift: [.control, .shift]
        }
    }
}

public struct ModifierDrag: Sendable, Equatable {
    public let start: CGPoint
    public let resize: Bool

    public init(start: CGPoint, resize: Bool) {
        self.start = start
        self.resize = resize
    }

    public func frame(from original: CGRect, to point: CGPoint) -> CGRect {
        let dx = point.x - start.x, dy = point.y - start.y
        guard resize else { return original.offsetBy(dx: dx, dy: dy) }
        let left = start.x < original.midX, top = start.y < original.midY
        let width = max(min(120, original.width), original.width + (left ? -dx : dx))
        let height = max(min(80, original.height), original.height + (top ? -dy : dy))
        return CGRect(x: left ? original.maxX - width : original.minX,
                      y: top ? original.maxY - height : original.minY, width: width, height: height)
    }
}

public enum Switcher {
    public static func editedLength(_ count: Int, key: UInt16) -> Int? {
        if key == 0x33 { return count > 0 ? count - 1 : nil }
        // ANSI printable keys only. Avoid labels, localization and allocation on the tap.
        guard key <= 0x32, key != 0x0A, key != 0x24, key != 0x30, key != 0x32,
              count < 80 else { return nil }
        return count + 1
    }

    public static func passthrough(_ bundle: String?) -> Bool {
        guard let id = bundle?.lowercased() else { return false }
        return ["com.parallels.", "com.vmware.", "com.microsoft.rdc", "com.microsoft.windowsapp",
                "com.apple.screensharing", "org.virtualbox.", "com.teamviewer.", "com.anydesk."].contains {
            id.hasPrefix($0)
        }
    }

    public static func matches(_ query: String, app: String, title: String?) -> Bool {
        var chars = (app + " " + (title ?? "")).lowercased().makeIterator()
        for target in query.lowercased() {
            while true {
                guard let c = chars.next() else { return false }
                if c == target { break }
            }
        }
        return true
    }
}

public enum StashEdge: String, Codable, Sendable, CaseIterable {
    case left, right, bottom

    public func tucked(_ frame: CGRect, in area: CGRect) -> CGRect {
        var result = Self.visible(frame, in: area)
        switch self {
        case .left: result.origin.x = area.minX - result.width + 24
        case .right: result.origin.x = area.maxX - 24
        case .bottom: result.origin.y = area.maxY - 24
        }
        return result
    }

    public func matches(_ frame: CGRect, strip: CGRect, tolerance: CGFloat = 6) -> Bool {
        guard frame.intersects(strip.insetBy(dx: -tolerance, dy: -tolerance)) else { return false }
        switch self {
        case .left: return abs(frame.maxX - strip.maxX) <= tolerance
        case .right: return abs(frame.minX - strip.minX) <= tolerance
        case .bottom: return abs(frame.minY - strip.minY) <= tolerance
        }
    }

    public static func recovery(original: CGRect, screen: String, displays: DisplaySnapshot) -> CGRect? {
        guard let display = displays.display(withUUID: screen) ?? displays.primary,
              !display.workArea.isEmpty else { return nil }
        return visible(original, in: display.workArea)
    }

    public static func visible(_ frame: CGRect, in area: CGRect) -> CGRect {
        let width = min(frame.width, area.width), height = min(frame.height, area.height)
        return CGRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                      y: min(max(frame.minY, area.minY), area.maxY - height),
                      width: width, height: height)
    }
}

public enum VeloRoute: Equatable, Sendable {
    case safe(SafeModeAction), present(PresentationPreset)
    case workspace(String)
    case layout(LayoutID), tile(AutoTilePreset), stash(StashEdge), peek, save, restore

    public init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "velo", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.hasPrefix("/") else { return nil }
        let value = String(parts.percentEncodedPath.dropFirst())
        switch parts.percentEncodedHost {
        case "safe":
            guard let action = SafeModeAction(rawValue: value) else { return nil }
            self = .safe(action)
        case "present":
            guard let preset = PresentationPreset(rawValue: value) else { return nil }
            self = .present(preset)
        case "workspace":
            guard let name = value.removingPercentEncoding, WorkspaceProfile.valid(name) else { return nil }
            self = .workspace(name)
        case "layout":
            guard let id = LayoutID(rawValue: value) else { return nil }
            self = .layout(id)
        case "tile":
            guard let preset = AutoTilePreset(rawValue: value) else { return nil }
            self = .tile(preset)
        case "stash":
            if value == "peek" { self = .peek; return }
            guard let edge = StashEdge(rawValue: value) else { return nil }
            self = .stash(edge)
        case "snapshot":
            switch value {
            case "save": self = .save
            case "restore": self = .restore
            default: return nil
            }
        default: return nil
        }
    }
}
