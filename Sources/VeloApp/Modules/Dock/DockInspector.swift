import ApplicationServices
import Cocoa

/// Hit-test result for a single macOS Dock tile in Quartz global coordinates.
public struct DockHoveredItem: Sendable, Equatable {
    public var bundleID: String?
    public var appURL: URL?
    public var title: String
    /// Quartz frame of the Dock tile (already magnified by the Dock).
    public var iconFrameQuartz: CGRect
    public var runningPID: pid_t?

    public init(
        bundleID: String?,
        appURL: URL?,
        title: String,
        iconFrameQuartz: CGRect,
        runningPID: pid_t?
    ) {
        self.bundleID = bundleID
        self.appURL = appURL
        self.title = title
        self.iconFrameQuartz = iconFrameQuartz
        self.runningPID = runningPID
    }
}

/// Bounded off-tap Dock accessibility inspector.
/// Never call from the CGEventTap thread; route through `AXExecutor.shared.run`.
public final class DockInspector: @unchecked Sendable {
    public static let shared = DockInspector()

    private let messagingTimeout: Float = 0.12
    private let maxAncestorDepth = 8

    private init() {}

    /// Resolve the Dock tile under a Quartz global point.
    /// Returns `nil` for Dock background, empty Dock space, or inaccessible tiles.
    public func itemAt(quartzPoint point: CGPoint, runningApplicationsOnly: Bool = false) -> DockHoveredItem? {
        guard let dockPID = dockPID() else { return nil }
        let appElement = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)

        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            appElement,
            Float(point.x),
            Float(point.y),
            &hitRef
        ) == .success, let hit = hitRef else {
            return nil
        }

        var elements: [AXUIElement] = []
        var current: AXUIElement? = hit
        for _ in 0..<maxAncestorDepth {
            guard let element = current else { break }
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            elements.append(element)
            if stringAttribute(element, kAXRoleAttribute as CFString) == "AXApplication" { break }
            current = elementAttribute(element, kAXParentAttribute as CFString)
        }

        var best: (score: Int, element: AXUIElement, frame: CGRect, title: String?, identifier: String?, url: URL?)?
        for (depth, element) in elements.enumerated() {
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            let role = stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
            if role == "AXApplication" { break }
            guard let frame = elementFrame(element), isPlausibleTileFrame(frame) else { continue }
            if runningApplicationsOnly {
                guard frame.contains(point),
                      stringAttribute(element, kAXSubroleAttribute as CFString) == (kAXApplicationDockItemSubrole as String),
                      (copyAttribute(element, kAXIsApplicationRunningAttribute as CFString) as? Bool) != false else { continue }
            }

            let title = stringAttribute(element, kAXTitleAttribute as CFString)
                ?? stringAttribute(element, "AXDescription" as CFString)
            let identifier = stringAttribute(element, "AXIdentifier" as CFString)
            let url = urlAttribute(element)

            var score = 0
            let loweredRole = role.lowercased()
            if loweredRole.contains("button") { score += 40 }
            if loweredRole.contains("dock") || loweredRole.contains("tile") { score += 35 }
            if url != nil { score += 25 }
            if let identifier, looksLikeBundleID(identifier) { score += 20 }
            if title?.isEmpty == false { score += 10 }
            score -= depth * 3

            if best == nil || score > best!.score {
                best = (score, element, frame, title, identifier, url)
            }
        }

        guard let candidate = best, candidate.score > 0 else { return nil }
        return resolveItem(
            frame: candidate.frame,
            title: candidate.title,
            identifier: candidate.identifier,
            url: candidate.url,
            runningApplicationsOnly: runningApplicationsOnly
        )
    }

    private func dockPID() -> pid_t? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.apple.dock"
        }?.processIdentifier
    }

    private func resolveItem(
        frame: CGRect,
        title: String?,
        identifier: String?,
        url: URL?,
        runningApplicationsOnly: Bool
    ) -> DockHoveredItem? {
        var bundleID = identifier.flatMap { looksLikeBundleID($0) ? $0 : nil }
        var appURL = url
        if bundleID == nil, let appURL {
            bundleID = Bundle(url: appURL)?.bundleIdentifier
        }

        let runningApps = NSWorkspace.shared.runningApplications
        var app = bundleID.flatMap { bid in
            runningApps.first { $0.bundleIdentifier == bid }
        }
        if app == nil, let appURL {
            let standardized = appURL.standardizedFileURL
            app = runningApps.first {
                $0.bundleURL == appURL || $0.bundleURL?.standardizedFileURL == standardized
            }
        }
        if app == nil, let title, !title.isEmpty, !runningApplicationsOnly || (bundleID == nil && appURL == nil) {
            // Title-only fallback: reject ambiguous matches when several running
            // apps share the same localized name — bundleID/URL matches above win.
            let matches = runningApps.filter {
                $0.localizedName == title || $0.bundleURL?.lastPathComponent == title
            }
            if matches.count == 1 { app = matches[0] }
        }
        if runningApplicationsOnly && app == nil { return nil }

        if let app {
            bundleID = app.bundleIdentifier ?? bundleID
            appURL = app.bundleURL ?? appURL
        }

        let resolvedTitle = app?.localizedName
            ?? (title?.isEmpty == false ? title : nil)
            ?? appURL?.deletingPathExtension().lastPathComponent
            ?? bundleID
            ?? "Dock"

        return DockHoveredItem(
            bundleID: bundleID,
            appURL: appURL,
            title: resolvedTitle,
            iconFrameQuartz: frame,
            runningPID: app?.processIdentifier
        )
    }

    private func isPlausibleTileFrame(_ frame: CGRect) -> Bool {
        frame.width >= 16 && frame.width <= 320
            && frame.height >= 16 && frame.height <= 320
            && !frame.isNull && !frame.isInfinite
    }

    private func looksLikeBundleID(_ value: String) -> Bool {
        value.contains(".") && !value.contains(" ") && value.count >= 5
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        guard let value = copyAttribute(element, attribute) else { return nil }
        return value as? String
    }

    private func urlAttribute(_ element: AXUIElement) -> URL? {
        if let value = copyAttribute(element, "AXURL" as CFString) {
            if let url = value as? URL { return url }
            if let string = value as? String, let url = URL(string: string) { return url }
            if let url = value as? NSURL { return url as URL }
        }
        return nil
    }

    private func elementAttribute(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private func elementFrame(_ element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionValue = positionRef,
              let sizeValue = sizeRef,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    private func copyAttribute(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value
    }
}
