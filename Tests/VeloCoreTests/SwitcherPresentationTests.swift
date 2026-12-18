import XCTest
import VeloCore

final class SwitcherPresentationTests: XCTestCase {
    func testHeroOnlyForSingleGroupedWindow() {
        for flat in [false, true] {
            for count in 0...9 {
                let layout = SwitcherLayout(flat: flat, appCount: 30, visibleWindows: count, workWidth: 1440)
                if count == 0 { XCTAssertEqual(layout.mode, .empty) }
                else if count == 1 && !flat {
                    XCTAssertEqual(layout.mode, .singleWindowHero)
                    XCTAssertEqual(layout.panelWidth, 600)
                    XCTAssertEqual(layout.windowContent, 564)
                    XCTAssertTrue(layout.scrollsApps)
                } else { XCTAssertEqual(layout.mode, .multiWindowGrid) }
                if flat { XCTAssertEqual(layout.appContent, 0) }
            }
        }
    }

    func testRailLimitsAndExactFit() {
        func layout(_ apps: Int, _ width: CGFloat) -> SwitcherLayout {
            SwitcherLayout(flat: false, appCount: apps, visibleWindows: 3, workWidth: width)
        }
        XCTAssertEqual(layout(9, 1600).appContent, 764)
        XCTAssertFalse(layout(9, 864).scrollsApps)
        XCTAssertTrue(layout(9, 863).scrollsApps)
        XCTAssertEqual(layout(100, 1600).appViewport, 780)
        XCTAssertEqual(layout(100, 640).panelWidth, 576)
        XCTAssertTrue(layout(100, 1600).scrollsApps)
    }

    func testFlatCapacityFitsDisplay() {
        for width in stride(from: CGFloat(320), through: 3000, by: 5) {
            let size = SwitcherLayout.pageCapacity(workWidth: width)
            XCTAssertTrue((1...9).contains(size))
            let layout = SwitcherLayout(flat: true, appCount: 0, visibleWindows: size, workWidth: width)
            XCTAssertLessThanOrEqual(layout.windowContent + 36, layout.panelWidth)
        }
    }

    func testCaptionFallbackAndMetadata() {
        func caption(_ title: String?, _ name: String?, _ fallback: String?) -> SwitcherCaption {
            SwitcherCaption(title: title, localizedName: name, fallbackName: fallback, bundleID: "com.test.app", display: "Display 2")
        }
        let titled = caption(" Notes ", "Mail", "Other")
        XCTAssertEqual(titled.title, "Notes")
        XCTAssertEqual(titled.subtitle, "Mail · Display 2")
        let untitled = caption(" \n ", "Mail", "Other")
        XCTAssertEqual(untitled.title, "Mail")
        XCTAssertEqual(untitled.subtitle, "Display 2")
        XCTAssertEqual(caption(nil, "", "Other").title, "Other")
        XCTAssertEqual(caption(nil, nil, " ").title, "com.test.app")
    }

    func testShortcutRoundTripIncludingPartialPages() {
        for capacity in 1...10 {
            for selection in 0..<23 {
                let page = SwitcherPage(count: 23, selection: selection, capacity: capacity)
                XCTAssertTrue(page.indices.contains(selection))
                XCTAssertLessThanOrEqual(page.indices.count, 9)
                for (offset, index) in page.indices.enumerated() {
                    XCTAssertEqual(page.shortcut(for: index, searching: false), offset + 1)
                    XCTAssertNil(page.shortcut(for: index, searching: true))
                    XCTAssertEqual(page.index(for: offset + 1), index)
                }
                XCTAssertNil(page.index(for: 0))
                XCTAssertNil(page.index(for: page.indices.count + 1))
            }
        }
        XCTAssertEqual(SwitcherPage(count: 13, selection: 12, capacity: 6).indices, 12..<13)
        XCTAssertNil(SwitcherPage(count: 0, selection: -1, capacity: 0).index(for: 1))
    }

    func testAppVisibilityAndCounts() {
        let hidden = SwitcherAppState(hidden: true, active: true, windowCount: 2)
        XCTAssertEqual(hidden.status, .hidden)
        XCTAssertEqual(hidden.iconOpacity, 0.55)
        XCTAssertEqual(hidden.countBadge, 2)
        let active = SwitcherAppState(hidden: false, active: true, windowCount: 1)
        XCTAssertEqual(active.status, .active)
        XCTAssertEqual(active.iconOpacity, 1)
        XCTAssertNil(active.countBadge)
        let running = SwitcherAppState(hidden: false, active: false, windowCount: nil)
        XCTAssertEqual(running.status, .running)
        XCTAssertNil(running.countBadge)
    }
}
