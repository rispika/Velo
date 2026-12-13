import Foundation
import XCTest
import VeloCore

final class UXPolishTests: XCTestCase {
    private let area = CGRect(x: -1200, y: 32, width: 1200, height: 800)
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    func testPinchEscapeAndDockScrollOwnership() {
        let queue = SPSCRingBuffer<TapIntent>(capacity: 16)
        var output = TapOutput(ring: queue, motionBox: TripleBuffer(initial: CoalescedMotion()))
        var state = TapState(), policy = TapPolicy()
        policy.trackFlowSessionActive = true
        XCTAssertFalse(state.isTrackFlowActive)
        for kind in [InputEventKind.keyDown, .keyUp] {
            let sample = InputSample(timestamp: 1, kind: kind, keyCode: EventRouter.kVK_Escape)
            XCTAssertEqual(EventRouter.route(sample: sample, policy: policy, state: &state, output: &output), .consume)
        }
        XCTAssertEqual(queue.pop(), .trackFlowCancel(generation: state.sessionGeneration))
        var pinch = TrackFlowFSM()
        _ = pinch.beginSession(now: 0, hasVacantSlots: false, phaseLessWheel: false)
        _ = pinch.handleMagnify(delta: -0.6, now: 0.1)
        XCTAssertEqual(pinch.cancelSession(), [.hideHUD])
        XCTAssertTrue(pinch.endSession().isEmpty)
        policy.trackFlowSessionActive = false
        policy.dockPreviewEnabled = true
        policy.dockPreviewPanelRect = area
        state.isPointerInDockZone = true
        func scroll(_ location: CGPoint, _ momentum: ScrollPhase) {
            let sample = InputSample(timestamp: 2, kind: .scrollWheel, location: location,
                                     deltaY: 5, momentumPhase: momentum)
            XCTAssertEqual(EventRouter.route(sample: sample, policy: policy, state: &state, output: &output), .pass)
        }
        scroll(area.origin, .none)
        scroll(.zero, .changed)
        XCTAssertNil(queue.pop())
        scroll(.zero, .none)
        XCTAssertEqual(queue.pop(), .dockPreviewScroll(deltaY: 5, location: .zero, generation: policy.generation))
        XCTAssertNil(queue.pop())
    }

    func testImportSanitizesAndReassignsShortcuts() throws {
        let suite = "VeloCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.update { $0.hasCompletedOnboarding = true }
        var config = VeloConfiguration()
        let key = ShortcutBinding(keyCode: 123, modifiers: [.option, .command])
        config.shortcuts = [ShortcutActionID.stashLeft.rawValue: key,
                            ShortcutActionID.leftHalf.rawValue: ShortcutBinding(keyCode: 0, modifiers: []),
                            ShortcutActionID.rightHalf.rawValue: ShortcutBinding(keyCode: 1, modifiers: .init(rawValue: 128))]
        config.snapMargin = 999
        config.edgeTriggerThreshold = -1
        try store.importJSON(JSONEncoder().encode(config))
        XCTAssertTrue(store.config.hasCompletedOnboarding)
        XCTAssertEqual(store.config.snapMargin, 32)
        XCTAssertEqual(store.config.edgeTriggerThreshold, 8)
        XCTAssertEqual(store.config.shortcuts, [ShortcutActionID.stashLeft.rawValue: key])
        XCTAssertNil(store.conflictingAction(for: key, excluding: .leftHalf))
        store.update { $0.power.stash = true }
        XCTAssertEqual(store.conflictingAction(for: key, excluding: .leftHalf), .stashLeft)
        store.update { $0.assignShortcut(key, to: .leftHalf) }
        XCTAssertEqual(store.config.shortcuts.values.filter { $0 == key }.count, 1)
        XCTAssertEqual(store.config.shortcuts[ShortcutActionID.leftHalf.rawValue], key)
        config.snapMargin = -1
        config.edgeTriggerThreshold = 999
        XCTAssertEqual(config.sanitized().snapMargin, 0)
        XCTAssertEqual(config.sanitized().edgeTriggerThreshold, 64)
    }

    func testRingClampAndExcludedForeground() {
        let center = RingSector.center(at: area.origin, in: area)
        XCTAssertEqual(center, CGPoint(x: -1088, y: 144))
        XCTAssertEqual(RingSector.center(at: CGPoint(x: 0, y: 832), in: area), CGPoint(x: -112, y: 720))
        XCTAssertNil(RingSector.select(from: center, to: CGPoint(x: center.x + 21, y: center.y)))
        XCTAssertEqual(RingSector.select(from: center, to: area.origin), .maximize)
        let windows = ["excluded", "editor"].map {
            WindowDescriptor(id: WindowID(1), owner: AppInstanceID(pid: 1, bundleID: $0), frame: area)
        }
        XCTAssertNil(RingSector.target(at: center, windows: windows, excluded: ["excluded"]))
        XCTAssertNil(RingSector.target(at: center, windows: []))
    }

    func testEscapeOwnsBothKeyEventsAndDragRemainder() {
        let queue = SPSCRingBuffer<TapIntent>(capacity: 16)
        var output = TapOutput(ring: queue, motionBox: TripleBuffer(initial: CoalescedMotion()))
        var state = TapState(), policy = TapPolicy()
        policy.ringKey = .f6
        policy.moveChord = [.option, .control]
        func consume(_ kind: InputEventKind, _ key: UInt16 = 0, _ flags: InputModifiers = []) {
            XCTAssertEqual(EventRouter.route(sample: InputSample(timestamp: 1, kind: kind, keyCode: key, modifiers: flags),
                                             policy: policy, state: &state, output: &output), .consume)
        }
        consume(.keyDown, 97)
        _ = queue.pop()
        consume(.keyDown, EventRouter.kVK_Escape)
        consume(.keyUp, EventRouter.kVK_Escape)
        XCTAssertEqual(queue.pop(), .ringEnd(nil, 0))
        consume(.keyUp, 97)
        _ = queue.pop()
        consume(.leftMouseDown, 0, policy.moveChord)
        _ = queue.pop()
        consume(.keyDown, EventRouter.kVK_Escape)
        consume(.keyUp, EventRouter.kVK_Escape)
        XCTAssertEqual(queue.pop(), .modifierCancel(0))
        consume(.leftMouseDragged)
        consume(.leftMouseUp)
        XCTAssertNil(queue.pop())
        XCTAssertNil(state.modifierStart)
    }

    func testRapidSearchDigitsBackspaceAndDirectJump() {
        var policy = TapPolicy(), state = TapState()
        policy.cmdTabWindowCount = 9
        policy.cmdTabWindowCountEpoch = 1
        let queue = SPSCRingBuffer<TapIntent>(capacity: 16)
        var output = TapOutput(ring: queue, motionBox: TripleBuffer(initial: CoalescedMotion()))
        func key(_ key: UInt16) -> TapIntent? {
            let sample = InputSample(timestamp: 1, kind: .keyDown, keyCode: key, modifiers: .command)
            XCTAssertEqual(EventRouter.route(sample: sample, policy: policy, state: &state, output: &output), .consume)
            return queue.pop()
        }
        _ = key(0x30)
        XCTAssertNil(key(0x33))
        for code: UInt16 in [0x23, 0x0F, 0x31, 0x15, 0x13] {
            XCTAssertEqual(key(code), .cmdTabSearch(code, 1))
        }
        XCTAssertTrue(Switcher.matches("PR 42", app: "Editor", title: "PR 42"))
        XCTAssertTrue(Switcher.matches("iterm2", app: "iTerm2", title: nil))
        for _ in 0..<5 { XCTAssertEqual(key(0x33), .cmdTabSearch(0x33, 1)) }
        XCTAssertNil(key(0x33))
        XCTAssertEqual(key(0x13), .cmdTabNumber(2, generation: 1))
    }

    func testStashRejectsManualReturnEvenWhenStripOverlaps() {
        for edge in StashEdge.allCases {
            let tucked = edge.tucked(area, in: area)
            let strip = tucked.intersection(area)
            XCTAssertTrue(edge.matches(tucked, strip: strip))
            XCTAssertTrue(edge.matches(tucked.offsetBy(dx: 1, dy: 1), strip: strip))
            XCTAssertFalse(edge.matches(area, strip: strip))
            XCTAssertFalse(edge.matches(tucked.offsetBy(dx: 2000, dy: 2000), strip: strip))
        }
    }

    func testManualDragReplacesSnapWithRestoreOnly() {
        var history = WindowHistory()
        let id = WindowID(123)
        history.recordVerifiedSnap(windowID: id, previousFrame: .zero, appliedFrame: area, isMaximize: true, now: 1)
        history.recordDrag(windowID: id, previousFrame: area)
        XCTAssertFalse(history.isWindowSnapped(id, currentSize: area.size))
        XCTAssertNil(history.maximizeUndo)
        XCTAssertEqual(history.popRestoreFrame(for: id), area)
    }

    func testWorkspaceRenameAndLinkEncoding() throws {
        func profile(_ name: String) -> WorkspaceProfile {
            WorkspaceProfile(name: name, layouts: [], island: .standard, focusApp: "", hideApps: "", mode: "")
        }
        let renamed = profile("  工作 #42 ? 50%  ")
        XCTAssertEqual(renamed.name, "工作 #42 ? 50%")
        XCTAssertEqual(renamed.replacing("Old", in: [profile("Old"), profile("Other")]), [renamed, profile("Other")])
        XCTAssertEqual(VeloRoute(try XCTUnwrap(renamed.link)), .workspace(renamed.name))
        XCTAssertNil(profile("a/b").link)
        XCTAssertNil(profile("  ").link)
        XCTAssertNil(VeloRoute(URL(string: "velo://unknown/action")!))
    }

    func testSnapGroupsDefaultAndPersistence() throws {
        var config = VeloConfiguration()
        config.power.flat = true
        let old = try JSONEncoder().encode(config)
        XCTAssertTrue(try JSONDecoder().decode(VeloConfiguration.self, from: old).power.snapGroups)
        config.power.snapGroups = false
        let saved = try JSONEncoder().encode(config)
        XCTAssertFalse(try JSONDecoder().decode(VeloConfiguration.self, from: saved).power.snapGroups)
    }

    func testVersionAndLocalizedResources() throws {
        func contents(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        func dictionary(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let plist = try dictionary("Info.plist")
        XCTAssertEqual(try contents("VERSION"), "1.2.2\n")
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "1.2.2")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "5")
        XCTAssertTrue(try contents("CHANGELOG.md").contains("## [Unreleased]\n\n## [1.2.2] - 2026-12-13"))
        XCTAssertTrue(try contents("project.yml").contains("INFOPLIST_FILE: \"$(VELO_SOURCE_ROOT)/Info.plist\""))
        XCTAssertTrue(try contents("Packaging/velo.rb").contains("@VERSION@"))
        let en = try dictionary("Resources/en.lproj/Localizable.strings")
        let zh = try dictionary("Resources/zh-Hans.lproj/Localizable.strings")
        XCTAssertEqual(Set(en.keys), Set(zh.keys))
        for key in ["switcher.noMatches", "switcher.search", "workspace.copy", "ring.cancel", "group.enabled", "power.confirmDelete", "shortcuts.confirmReset"] {
            XCTAssertNotNil(en[key])
        }
    }
}
