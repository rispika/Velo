import Foundation
import XCTest
import VeloCore

final class PowerFeatureTests: XCTestCase {
    private let area = CGRect(x: -1000, y: 20, width: 1000, height: 800)

    private func screen(_ id: UInt32, _ uuid: String, _ frame: CGRect) -> DisplayInfo {
        DisplayInfo(id: id, uuid: uuid, bounds: frame, visibleFrame: frame, workArea: frame, safeFrame: frame)
    }

    private func displays(_ screens: [DisplayInfo]) -> DisplaySnapshot {
        DisplaySnapshot(generation: 1, primaryID: 1, appKitFlipY: 800, displays: screens)
    }

    private func window(_ id: UInt64, _ title: String, _ x: CGFloat, app: String = "app") -> WindowDescriptor {
        WindowDescriptor(id: WindowID(id), owner: AppInstanceID(pid: 1, bundleID: app),
                         frame: CGRect(x: x, y: 100, width: 400, height: 200), title: title)
    }

    func testProfileRoundTripAndTopology() throws {
        let a = screen(1, "a", area)
        let b = screen(2, "b", area.offsetBy(dx: 1000, dy: 0))
        let old = displays([b, a])
        XCTAssertEqual(old.signature, displays([a, b]).signature)
        let one = window(1, "doc", -900), two = window(2, "doc", -500)
        let profile = DisplayProfile(name: "Work", displays: old, windows: [one, two])
        XCTAssertEqual(try JSONDecoder().decode(DisplayProfile.self, from: JSONEncoder().encode(profile)), profile)
        XCTAssertNil(profile.plan(displays: displays([b]), windows: [one]))
        let changed = displays([b, screen(5, "a", CGRect(x: -2000, y: 0, width: 2000, height: 1600))])
        let plan = try XCTUnwrap(profile.plan(displays: changed,
            windows: [two, window(3, "doc", 0, app: "other"), window(4, "doc", 0)]))
        XCTAssertEqual(plan.placements.map(\.windowID), [two.id, WindowID(4)])
        XCTAssertEqual(plan.placements.last?.targetDisplayID, 5)
        XCTAssertEqual(plan.placements.last?.targetFrame, CGRect(x: -1800, y: 160, width: 800, height: 400))
        XCTAssertEqual(profile.plan(displays: old, windows: [two])?.placements.count, 1)
        let reopened = try XCTUnwrap(profile.plan(displays: old, windows: [
            window(5, "different", 0), window(6, "doc", 0), window(7, "extra", 0)
        ]))
        XCTAssertEqual(reopened.placements.map(\.windowID), [WindowID(6), WindowID(5)])
        XCTAssertEqual(reopened.placements.map(\.targetFrame), [one.frame!, two.frame!])
        XCTAssertNil(profile.plan(displays: old, windows: [window(5, "different", 0, app: "other")]))
        XCTAssertFalse(old.shouldRestore(after: old.signature, fromWake: false))
        XCTAssertTrue(old.shouldRestore(after: old.signature, fromWake: true))
        XCTAssertFalse(displays([a]).shouldRestore(after: ["a"], fromWake: true))
        XCTAssertTrue(displays([a]).shouldRestore(after: old.signature, fromWake: false))
    }

    func testDragAnchorsAndMinimumSize() {
        for x in [area.minX, area.maxX] {
            for y in [area.minY, area.maxY] {
                let drag = ModifierDrag(start: CGPoint(x: x, y: y), resize: true)
                let result = drag.frame(from: area, to: CGPoint(x: x + 30, y: y + 10))
                XCTAssertEqual(x == area.minX ? result.maxX : result.minX, x == area.minX ? area.maxX : area.minX)
                XCTAssertEqual(y == area.minY ? result.maxY : result.minY, y == area.minY ? area.maxY : area.minY)
            }
        }
        let minFrame = ModifierDrag(start: area.origin, resize: true).frame(from: area, to: CGPoint(x: 9999, y: 9999))
        XCTAssertEqual(minFrame.size, CGSize(width: 120, height: 80))
        XCTAssertEqual(ModifierDrag(start: .zero, resize: false).frame(from: area, to: CGPoint(x: -2, y: 4)),
                       area.offsetBy(dx: -2, dy: 4))
    }

    func testModifierOwnershipAndReset() {
        let ring = SPSCRingBuffer<TapIntent>(capacity: 16)
        let box = TripleBuffer(initial: CoalescedMotion())
        var output = TapOutput(ring: ring, motionBox: box)
        var state = TapState(), policy = TapPolicy()
        policy.resizeChord = DragChord.controlOptionShift.modifiers
        policy.moveChord = DragChord.controlOption.modifiers
        func route(_ kind: InputEventKind, _ flags: InputModifiers = []) -> TapDisposition {
            EventRouter.route(sample: InputSample(timestamp: 7, kind: kind, modifiers: flags),
                              policy: policy, state: &state, output: &output)
        }
        XCTAssertEqual(route(.leftMouseDown, policy.resizeChord), .consume)
        XCTAssertEqual(ring.pop(), .modifierBegin(ModifierDrag(start: .zero, resize: true), 7, 0))
        XCTAssertEqual(route(.leftMouseDragged), .consume)
        XCTAssertEqual(box.readLatest().modifierStart, 7)
        XCTAssertEqual(route(.leftMouseUp), .consume)
        XCTAssertEqual(ring.pop(), .modifierEnd(.zero, 0))
        XCTAssertEqual(route(.leftMouseDown, policy.moveChord), .consume)
        state.resetActiveSessions()
        XCTAssertNil(state.modifierStart)
        XCTAssertEqual(route(.leftMouseDown), .pass)
    }

    func testModifierDragHotPath() {
        let box = TripleBuffer(initial: CoalescedMotion())
        var output = TapOutput(ring: SPSCRingBuffer<TapIntent>(capacity: 16), motionBox: box)
        var state = TapState(), policy = TapPolicy()
        policy.moveChord = [.control, .option]
        _ = EventRouter.route(sample: InputSample(timestamp: 1, kind: .leftMouseDown, modifiers: policy.moveChord),
                              policy: policy, state: &state, output: &output)
        let iterations = 100_000
        let start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<iterations {
            let sample = InputSample(timestamp: Double(i + 2), kind: .leftMouseDragged)
            _ = EventRouter.route(sample: sample, policy: policy, state: &state, output: &output)
        }
        let average = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations) / 1000
        XCTAssertEqual(box.readLatest().timestamp, Double(iterations + 1))
        print("[BENCH] Modifier drag routing avg = \(String(format: "%.3f", average)) µs over \(iterations) events")
        XCTAssertLessThan(average, 5)
    }

    func testWideIslandAndSeams() {
        let model = SnapIslandModel(preset: .wide)
        XCTAssertEqual(model.cards[1].zones.map(\.layout), [.firstFourth, .centerHalf, .lastFourth])
        for card in model.cards {
            for zone in card.zones {
                XCTAssertEqual(model.hitTest(panelPoint: CGPoint(x: zone.frame.midX, y: zone.frame.midY)), zone)
            }
        }
        XCTAssertEqual(AutoTilePreset.wide.slots.map(\.w), [0.5, 0.25, 0.25])
        for preset in [AutoTilePreset.left70, .right70] {
            let frames = preset.slots.map { $0.resolved(in: area, gap: 10) }
            XCTAssertEqual(frames[1].minX - frames[0].maxX, 10)
        }
    }

    func testFlatSearchTriggerAndCompatibility() throws {
        var config = try JSONDecoder().decode(VeloConfiguration.self, from: JSONEncoder().encode(VeloConfiguration()))
        XCTAssertFalse(config.power.optionTab)
        config.power.optionTab = true
        config.power.flat = true
        XCTAssertEqual(try JSONDecoder().decode(VeloConfiguration.self, from: JSONEncoder().encode(config)), config)
        XCTAssertTrue(Switcher.matches("sfrdc", app: "Safari", title: "Document"))
        XCTAssertFalse(Switcher.matches("cfs", app: "Safari", title: "Document"))
        XCTAssertTrue(Switcher.passthrough("com.microsoft.rdc.macos"))
        XCTAssertTrue(Switcher.passthrough("com.parallels.desktop.console"))
        XCTAssertTrue(Switcher.passthrough("com.vmware.fusion"))
        XCTAssertFalse(Switcher.passthrough("com.apple.Safari"))
        var policy = TapPolicy(), state = TapState()
        policy.switcherTrigger = .option
        let ring = SPSCRingBuffer<TapIntent>(capacity: 16)
        var output = TapOutput(ring: ring, motionBox: TripleBuffer(initial: CoalescedMotion()))
        func route(_ key: UInt16, _ mods: InputModifiers, kind: InputEventKind = .keyDown) -> TapDisposition {
            EventRouter.route(sample: InputSample(timestamp: 1, kind: kind, keyCode: key, modifiers: mods),
                              policy: policy, state: &state, output: &output)
        }
        XCTAssertEqual(route(48, .command), .pass)
        XCTAssertEqual(route(48, .option), .consume)
        _ = ring.pop()
        XCTAssertEqual(route(12, .option), .consume)
        XCTAssertEqual(ring.pop(), .cmdTabSearch(12, 1))
        _ = route(0, [], kind: .flagsChanged)
        XCTAssertEqual(ring.pop(), .cmdTabCommit(generation: 1))
    }

    func testStashStripAndDisconnectedScreenRecovery() {
        let fallback = CGRect(x: 0, y: 32, width: 640, height: 480)
        let connected = displays([screen(1, "main", fallback), screen(2, "external", area)])
        let disconnected = displays([screen(1, "main", fallback)])
        XCTAssertEqual(StashEdge.recovery(original: area, screen: "external", displays: connected), area)
        XCTAssertEqual(StashEdge.recovery(original: area, screen: "external", displays: disconnected), fallback)
        XCTAssertNil(StashEdge.recovery(original: area, screen: "external", displays: .empty))
        for edge in StashEdge.allCases {
            let tucked = edge.tucked(area, in: area)
            let strip = tucked.intersection(area)
            XCTAssertEqual(edge == .bottom ? strip.height : strip.width, 24)
            XCTAssertEqual(StashEdge.visible(area, in: fallback), fallback)
            XCTAssertTrue(fallback.contains(StashEdge.visible(tucked, in: fallback)))
        }
    }

    func testStrictRouteAllowlist() {
        func parse(_ value: String) -> VeloRoute? { URL(string: value).flatMap(VeloRoute.init) }
        XCTAssertEqual(parse("velo://layout/left70"), .layout(.left70))
        XCTAssertEqual(parse("velo://tile/wide"), .tile(.wide))
        XCTAssertEqual(parse("velo://snapshot/save"), .save)
        XCTAssertEqual(parse("velo://snapshot/restore"), .restore)
        XCTAssertEqual(parse("velo://stash/peek"), .peek)
        XCTAssertEqual(parse("velo://stash/bottom"), .stash(.bottom))
        for action in [SafeModeAction.on, .off, .toggle] {
            XCTAssertEqual(parse("velo://safe/\(action.rawValue)"), .safe(action))
        }
        for preset in PresentationPreset.allCases {
            XCTAssertEqual(parse("velo://present/\(preset.rawValue)"), .present(preset))
        }
        for invalid in ["velo://%73afe/on", "velo://safe/yes", "velo://safe/%6Fn", "velo://safe/off?confirm", "velo://safe/on/",
                        "velo://present/4k", "velo://present/1080p#x", "velo://user@present/900p",
                        "http://tile/wide", "velo://layout/quitApp", "velo://stash/right/extra",
                        "velo://user@stash/left", "velo://snapshot/save?a", "velo://tile/%77ide"] {
            XCTAssertNil(parse(invalid))
        }
    }
}
