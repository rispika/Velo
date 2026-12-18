import Foundation

public struct SafeModePolicy: Sendable, Equatable {
    public static let recommended = [
        "com.tencent.xinWeChat", "com.tencent.qq", "com.tencent.WeWorkMac",
        "com.tinyspeck.slackmacgap", "com.electron.lark", "com.bytedance.feishu",
        "com.apple.mail", "com.apple.MobileSMS", "com.apple.Notes", "com.1password.1password"
    ]
    private let ids: Set<String>
    private let keywords: [String]

    public init(bundleIDs: [String] = recommended, titleKeywords: [String] = []) {
        ids = Set(bundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        keywords = titleKeywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public var usesTitles: Bool { !keywords.isEmpty }

    public func matches(_ bundleID: String, title: String? = nil) -> Bool {
        ids.contains(bundleID.lowercased()) || keywords.contains {
            title?.range(of: $0, options: .caseInsensitive) != nil
        }
    }

    public func matches(_ window: WindowDescriptor) -> Bool {
        matches(window.owner.bundleID, title: window.title)
    }

    public func redactedTitle(appName: String) -> String {
        let result = L10n.format("safe.redacted", appName)
        return result == "safe.redacted" ? "\(appName) (title hidden)" : result
    }
}

public struct MeetingDetectorPolicy: Sendable {
    private static let clients: Set<String> = [
        "us.zoom.xos", "com.tencent.meeting", "com.tencent.wemeet", "com.electron.lark",
        "com.bytedance.feishu", "com.microsoft.teams", "com.microsoft.teams2",
        "com.cisco.webexmeetingsapp", "com.cisco.webex2", "com.apple.facetime",
        "com.obsproject.obs-studio", "com.loom.desktop", "com.loom.desktop-app"
    ]
    private var since: TimeInterval?
    private var entered: TimeInterval = 0
    public private(set) var automatic = false
    public private(set) var effectiveSafeMode = false
    public init() {}

    /// Confirm two seconds of activity, hold for 20s and require eight quiet seconds to leave.
    @discardableResult
    public mutating func update(running: Set<String>, microphone: Bool, now: TimeInterval,
                                manual: Bool? = nil) -> Bool {
        let signal = microphone && running.contains { Self.clients.contains($0.lowercased()) }
        if signal == automatic {
            since = nil
        } else if let since {
            if signal ? now - since >= 2 : (now - since >= 8 && now - entered >= 20) {
                automatic = signal
                if signal { entered = now }
                self.since = nil
            }
        } else {
            since = now
        }
        effectiveSafeMode = manual ?? automatic
        return effectiveSafeMode
    }
}

public enum SafeModeAction: String, Sendable { case on, off, toggle }

public enum PresentationPreset: String, CaseIterable, Sendable {
    case hd1080 = "1080p", hd720 = "720p", hd900 = "900p"

    public var width: Int {
        switch self { case .hd1080: 1920; case .hd720: 1280; case .hd900: 1600 }
    }

    public func frame(in area: CGRect) -> CGRect {
        guard !area.isEmpty else { return .zero }
        let w = min(CGFloat(width), area.width, area.height * 16 / 9)
        let h = w * 9 / 16
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }
}
