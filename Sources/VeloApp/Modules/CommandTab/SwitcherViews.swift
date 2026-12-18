import Cocoa
import VeloCore

@MainActor
enum SwitcherStyle {
    static var accent: NSColor { .controlAccentColor }
    static var secondary: NSColor { .white.withAlphaComponent(0.76) }

    static func label(_ text: String, size: CGFloat = 11, weight: NSFont.Weight = .medium,
                      color: NSColor = .white) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.sizeToFit()
        return field
    }

    static func surface(_ view: NSView, color: NSColor, radius: CGFloat = 0,
                        stroke: NSColor = .clear, line: CGFloat = 0) {
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
        view.layer?.cornerRadius = radius
        view.layer?.borderColor = stroke.cgColor
        view.layer?.borderWidth = line
    }

    static func chip(_ text: String, tint: NSColor = .white) -> NSView {
        let label = label(text, size: 11, weight: .semibold)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: max(20, ceil(label.frame.width) + 8), height: 20))
        surface(view, color: tint.withAlphaComponent(0.15), radius: 5,
                stroke: tint.withAlphaComponent(0.22), line: 0.5)
        label.setFrameOrigin(NSPoint(x: (view.frame.width - label.frame.width) / 2,
                                     y: floor((20 - label.frame.height) / 2)))
        view.addSubview(label)
        return view
    }

    static func separator(in view: NSView, y: CGFloat, pixel: CGFloat) {
        let rule = NSView(frame: NSRect(x: 0, y: y, width: view.bounds.width, height: pixel))
        surface(rule, color: .white.withAlphaComponent(0.16))
        view.addSubview(rule)
    }
}

/// A fixed viewport keeps the document's natural width independent of the panel.
final class SwitcherRail: NSScrollView {
    func arrange(_ items: [NSView], contentWidth: CGFloat, viewport: NSRect) {
        borderType = .noBorder
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        frame = viewport
        let document = documentView ?? NSView()
        document.frame = NSRect(x: 0, y: 0, width: max(contentWidth, viewport.width), height: viewport.height)
        if documentView == nil { documentView = document }
        if document.subviews != items { document.subviews = items }
        var x = floor((document.frame.width - contentWidth) / 2)
        for item in items {
            item.setFrameOrigin(NSPoint(x: x, y: (viewport.height - item.frame.height) / 2))
            x += item.frame.width + SwitcherLayout.gap
        }
    }

    func reveal(_ item: NSView, animated: Bool) {
        let visible = contentView.bounds
        let x = min(item.frame.minX, max(visible.minX, item.frame.maxX - visible.width))
        guard x != visible.minX else { return }
        let point = NSPoint(x: x, y: 0)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.13
                contentView.animator().setBoundsOrigin(point)
            }
        } else {
            contentView.scroll(to: point)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        let limit = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
        let x = contentView.bounds.minX - delta * (event.hasPreciseScrollingDeltas ? 1 : 24)
        contentView.scroll(to: NSPoint(x: min(limit, max(0, x)), y: 0))
    }
}

class ClickableView: NSView {
    var onClick: (() -> Void)?
    var selected = false { didSet { refresh() } }
    private var hovered = false { didSet { refresh() } }
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    private func refresh() {
        let fill = selected ? SwitcherStyle.accent.withAlphaComponent(hovered ? 0.34 : 0.23)
                            : NSColor.white.withAlphaComponent(hovered ? 0.13 : 0.035)
        SwitcherStyle.surface(self, color: fill, radius: 13, stroke: selected ? SwitcherStyle.accent : .clear,
                              line: selected ? 1.5 : 0)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class SwitcherAppCell: ClickableView {
    private let lock = NSImageView()
    private let icon = NSImageView()
    private let indicator = NSImageView()
    private let count = SwitcherStyle.label("", size: 10, weight: .semibold)
    private let name = SwitcherStyle.label("", size: 10)

    func configure(app: NSRunningApplication, state: SwitcherAppState) {
        frame.size = NSSize(width: SwitcherLayout.appWidth, height: 88)
        if icon.superview == nil {
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.image = app.icon ?? ThumbnailCache.shared.appIcon(for: app.processIdentifier)
            icon.frame = NSRect(x: 14, y: 34, width: 48, height: 48)
            name.frame = NSRect(x: 2, y: 7, width: 72, height: 14)
            name.alignment = .center
            name.stringValue = app.localizedName ?? L10n.text("switcher.appFallback")
            if name.intrinsicContentSize.width > 72 {
                name.font = .systemFont(ofSize: 10, weight: .medium, width: .condensed)
            }
            if name.intrinsicContentSize.width > 72 {
                name.font = .systemFont(ofSize: 9, weight: .medium, width: .condensed)
            }
            count.alignment = .center
            SwitcherStyle.surface(count, color: .init(white: 0.21, alpha: 1), radius: 7)
            lock.frame = NSRect(x: 47, y: 31, width: 18, height: 18)
            lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: L10n.text("safe.title"))
            lock.contentTintColor = .white
            SwitcherStyle.surface(lock, color: .darkGray, radius: 9)
            subviews = [icon, indicator, name, count, lock]
        }
        lock.isHidden = !state.protected
        icon.alphaValue = state.iconOpacity
        let hidden = state.status == .hidden
        toolTip = name.stringValue + (hidden ? " · " + L10n.text("switcher.hidden") : "")
        indicator.image = hidden ? NSImage(systemSymbolName: "eye.slash", accessibilityDescription: toolTip) : nil
        indicator.contentTintColor = SwitcherStyle.secondary
        if hidden {
            indicator.frame = NSRect(x: 30, y: 21, width: 16, height: 13)
            SwitcherStyle.surface(indicator, color: .clear)
        } else {
            let active = state.status == .active
            indicator.frame = NSRect(x: 36, y: 25, width: 4, height: 4)
            SwitcherStyle.surface(indicator, color: .white.withAlphaComponent(active ? 1 : 0.4), radius: 2)
        }
        count.isHidden = state.countBadge == nil
        if let value = state.countBadge {
            count.stringValue = String(value)
            let width = max(16, ceil(count.intrinsicContentSize.width) + 5)
            count.frame = NSRect(x: bounds.width - width - 4, y: 64, width: width, height: 16)
        }
    }
}

final class WindowCardView: ClickableView {
    let imageView = NSImageView()
    var descriptor: WindowDescriptor?

    override func mouseDown(with event: NSEvent) { PreviewDrag.shared.begin() }
    override func mouseDragged(with event: NSEvent) {
        if let descriptor { PreviewDrag.shared.move(descriptor) }
    }
    override func mouseUp(with event: NSEvent) {
        if let descriptor { PreviewDrag.shared.end(descriptor) { onClick?() } }
    }

    func configure(caption: SwitcherCaption, digit: Int?, hero: Bool, width: CGFloat,
                   group: String, minimized: Bool, pixel: CGFloat) {
        frame.size = NSSize(width: width, height: 164)
        let previewWidth = hero ? min(240, floor(width * 0.45)) : width - 16
        imageView.frame = NSRect(x: 8, y: hero ? 8 : 58, width: previewWidth, height: hero ? 148 : 98)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        SwitcherStyle.surface(imageView, color: .black.withAlphaComponent(0.32), radius: 8,
                              stroke: .white.withAlphaComponent(0.22), line: pixel)
        imageView.layer?.masksToBounds = true
        addSubview(imageView)

        let left = hero ? imageView.frame.maxX + 18 : 8
        let title = SwitcherStyle.label(caption.title, size: hero ? 16 : 12, weight: .semibold)
        var titleX = left
        if let digit {
            let key = SwitcherStyle.chip(String(digit))
            key.setFrameOrigin(NSPoint(x: left, y: hero ? 18 : 30))
            addSubview(key)
            if hero {
                let hint = SwitcherStyle.label(L10n.text("switcher.select"), color: SwitcherStyle.secondary)
                hint.setFrameOrigin(NSPoint(x: key.frame.maxX + 5, y: 21))
                addSubview(hint)
            } else { titleX = key.frame.maxX + 5 }
        }
        if hero {
            title.maximumNumberOfLines = 2
            title.cell?.wraps = true
            title.cell?.truncatesLastVisibleLine = true
        }
        title.frame = NSRect(x: titleX, y: hero ? 105 : 32, width: width - titleX - 8, height: hero ? 41 : 16)
        addSubview(title)
        let subtitle = SwitcherStyle.label(caption.subtitle, size: hero ? 12 : 10, color: SwitcherStyle.secondary)
        var subtitleX = left
        if !group.isEmpty {
            let badge = SwitcherStyle.chip(group, tint: .systemTeal)
            badge.setFrameOrigin(NSPoint(x: left, y: hero ? 52 : 6))
            addSubview(badge)
            subtitleX = badge.frame.maxX + 5
        }
        if minimized {
            let badge = SwitcherStyle.chip(L10n.text("window.minimized"))
            SwitcherStyle.surface(badge, color: .init(white: 0.12, alpha: 0.94), radius: 5)
            badge.setFrameOrigin(NSPoint(x: hero ? subtitleX : imageView.frame.maxX - badge.frame.width - 5,
                                         y: hero ? 52 : imageView.frame.maxY - 25))
            addSubview(badge)
        }
        if hero { subtitleX = left }
        subtitle.frame = NSRect(x: subtitleX, y: hero ? 82 : 8, width: max(0, width - subtitleX - 8), height: 16)
        addSubview(subtitle)
        toolTip = [caption.title, caption.subtitle, toolTip].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension SwitcherStyle {
    static func searchBar(width: CGFloat, query: String, matches: Int?) -> NSView {
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 38))
        surface(bar, color: .black.withAlphaComponent(0.28), radius: 11,
                stroke: accent.withAlphaComponent(0.85), line: 1)
        let icon = NSImageView(frame: NSRect(x: 12, y: 11, width: 16, height: 16))
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = secondary
        let counter = chip(matches.map {
            $0 == 1 ? L10n.text("switcher.oneMatch") : L10n.format("switcher.matches", $0)
        } ?? "…")
        counter.setFrameOrigin(NSPoint(x: width - counter.frame.width - 10, y: 9))
        let text = label(query.isEmpty ? L10n.text("switcher.search") : query,
                         size: 14, color: query.isEmpty ? secondary : .white)
        text.lineBreakMode = .byTruncatingHead
        text.frame = NSRect(x: 38, y: 10, width: max(0, min(text.frame.width, counter.frame.minX - 52)), height: 19)
        let caret = NSView(frame: NSRect(x: query.isEmpty ? 34 : text.frame.maxX + 1, y: 10, width: 2, height: 18))
        surface(caret, color: accent, radius: 1)
        bar.subviews = [icon, text, caret, counter]
        return bar
    }

    static func footer(width: CGFloat, page: SwitcherPage?, total: Int, pixel: CGFloat) -> NSView {
        let footer = NSView()
        surface(footer, color: NSColor(white: 0.105, alpha: 0.97))
        let shortcuts = [
            page == nil ? (L10n.text("switcher.type"), "switcher.find") : ("↑↓", "switcher.pages"),
            ("⌃W", "switcher.close"), ("⌃Q", "switcher.quit"), ("⌃H", "switcher.hide"),
            ("⏎", "switcher.select"), (L10n.text("switcher.esc"), "switcher.cancel")
        ]
        var groups = shortcuts.map { key, action in
            let keycap = chip(key)
            let text = label(L10n.text(action), color: secondary)
            text.setFrameOrigin(NSPoint(x: keycap.frame.width + 3, y: floor((20 - text.frame.height) / 2)))
            let group = NSView(frame: NSRect(x: 0, y: 0, width: text.frame.maxX, height: 20))
            group.subviews = [keycap, text]
            return group
        }
        if let page {
            let range = page.indices.isEmpty ? "0" : "\(page.indices.lowerBound + 1)–\(page.indices.upperBound)"
            let counter = label("\(range) / \(total)", weight: .semibold)
            counter.frame.size.height = 20
            groups.append(counter)
        }
        // Wrap whole shortcuts together on narrow displays, preserving both corner insets.
        let available = width - 36
        var rows: [[NSView]] = [[]]
        var used: CGFloat = 0
        for group in groups {
            if used + group.frame.width > available && used > 0 {
                rows.append([])
                used = 0
            }
            rows[rows.count - 1].append(group)
            used += group.frame.width + 10
        }
        footer.frame.size = NSSize(width: width, height: 43 + CGFloat(rows.count - 1) * 26)
        for (index, row) in rows.reversed().enumerated() {
            let span = row.reduce(CGFloat.zero) { $0 + $1.frame.width } + CGFloat(row.count - 1) * 10
            var x = page == nil ? floor((width - span) / 2) : 18
            for group in row {
                if page != nil && group === groups.last { x = width - group.frame.width - 18 }
                group.setFrameOrigin(NSPoint(x: x, y: 13 + CGFloat(index) * 26))
                footer.addSubview(group)
                x += group.frame.width + 10
            }
        }
        separator(in: footer, y: footer.bounds.height - pixel, pixel: pixel)
        return footer
    }
}
