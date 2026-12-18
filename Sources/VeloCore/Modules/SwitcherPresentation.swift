import Foundation

/// One source of truth for rendered cards, published count and page-local shortcuts.
public struct SwitcherPage: Equatable, Sendable {
    public let indices: Range<Int>

    public init(count: Int, selection: Int, capacity: Int) {
        let end = max(0, count)
        let size = min(9, max(1, capacity))
        let start = max(0, min(selection, end - 1)) / size * size
        indices = start..<(start + min(size, end - start))
    }

    public func index(for digit: Int) -> Int? {
        guard digit > 0, digit <= indices.count else { return nil }
        return indices.lowerBound + digit - 1
    }

    public func shortcut(for index: Int, searching: Bool) -> Int? {
        guard !searching, indices.contains(index) else { return nil }
        return index - indices.lowerBound + 1
    }
}

public struct SwitcherLayout: Sendable {
    public enum Mode: Sendable { case empty, singleWindowHero, multiWindowGrid }
    public static let appWidth: CGFloat = 76
    public static let cardWidth: CGFloat = 168
    public static let gap: CGFloat = 10
    public static let inset: CGFloat = 18
    public let mode: Mode
    public let panelWidth: CGFloat
    public let appViewport: CGFloat
    public let appContent: CGFloat
    public let windowContent: CGFloat
    public var scrollsApps: Bool { appContent > appViewport }

    public static func pageCapacity(workWidth: CGFloat) -> Int {
        let available = workWidth - 64 - 2 * inset
        return max(1, min(9, Int((available + gap) / (cardWidth + gap))))
    }

    public init(flat: Bool, appCount: Int, visibleWindows: Int, workWidth: CGFloat) {
        mode = visibleWindows <= 0 ? .empty : (!flat && visibleWindows == 1 ? .singleWindowHero : .multiWindowGrid)
        let limit = max(1, workWidth - 64)
        let padding = 2 * Self.inset
        func span(_ count: Int, width: CGFloat) -> CGFloat {
            max(0, CGFloat(count) * (width + Self.gap) - Self.gap)
        }
        appContent = flat ? 0 : span(appCount, width: Self.appWidth)
        let rail = mode == .multiWindowGrid ? min(780, appContent) : 0
        let cards = span(visibleWindows, width: Self.cardWidth)
        panelWidth = min(limit, max(600, max(rail, cards) + padding))
        appViewport = min(780, max(0, panelWidth - padding))
        windowContent = mode == .singleWindowHero ? max(0, panelWidth - padding) : cards
    }
}

public struct SwitcherCaption: Equatable, Sendable {
    public let title: String
    public let subtitle: String

    public init(title: String?, localizedName: String?, fallbackName: String?, bundleID: String, display: String?) {
        func clean(_ value: String?) -> String? {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        let name = clean(localizedName) ?? clean(fallbackName)
        self.title = clean(title) ?? name ?? bundleID
        subtitle = [name == self.title ? nil : name, clean(display)].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct SwitcherAppState: Equatable, Sendable {
    public enum Status: Sendable { case hidden, active, running }
    public let status: Status
    public let countBadge: Int?
    public let protected: Bool
    public var iconOpacity: CGFloat { (status == .hidden ? 0.55 : 1) * (protected ? 0.72 : 1) }

    public init(hidden: Bool, active: Bool, windowCount: Int?, protected: Bool = false) {
        self.protected = protected
        status = hidden ? .hidden : (active ? .active : .running)
        countBadge = windowCount.flatMap { $0 > 1 ? $0 : nil }
    }
}
