import CoreGraphics
import Foundation
import XCTest
import VeloCore

final class DisplayNavigationTests: XCTestCase {

    // MARK: - Fixtures

    private func display(
        _ id: CGDirectDisplayID,
        _ x: CGFloat,
        _ y: CGFloat,
        _ w: CGFloat,
        _ h: CGFloat,
        workInset: CGFloat = 0
    ) -> DisplayInfo {
        let bounds = CGRect(x: x, y: y, width: w, height: h)
        let work = bounds.insetBy(dx: workInset, dy: workInset)
        return DisplayInfo(
            id: id,
            uuid: "UUID-\(id)",
            bounds: bounds,
            visibleFrame: work,
            workArea: work,
            safeFrame: bounds,
            isPrimary: id == 1
        )
    }

    private func snapshot(_ displays: [DisplayInfo]) -> DisplaySnapshot {
        DisplaySnapshot(generation: 7, primaryID: displays.first?.id ?? 0, appKitFlipY: 1080, displays: displays)
    }

    private func window(
        _ rawID: UInt64,
        frame: CGRect,
        displayID: CGDirectDisplayID? = nil,
        state: WindowState = WindowState()
    ) -> WindowDescriptor {
        WindowDescriptor(
            id: WindowID(rawID),
            owner: AppInstanceID(pid: pid_t(rawID % 100 + 1), bundleID: "com.test.app\(rawID)"),
            cgID: CGWindowID(rawID),
            frame: frame,
            title: "Window \(rawID)",
            displayID: displayID,
            state: state
        )
    }

    // MARK: - 1. Physical directional display topology

    func testDualHorizontalDisplaysFindPhysicalNeighborAndNilAtEdges() {
        let left = display(1, 0, 0, 1920, 1080)
        let right = display(2, 1920, 0, 2560, 1440)
        let snap = snapshot([left, right])

        XCTAssertEqual(snap.neighbor(from: 1, direction: .right)?.id, 2)
        XCTAssertEqual(snap.neighbor(from: 2, direction: .left)?.id, 1)
        XCTAssertNil(snap.neighbor(from: 1, direction: .left))
        XCTAssertNil(snap.neighbor(from: 1, direction: .up))
        XCTAssertNil(snap.neighbor(from: 1, direction: .down))
        XCTAssertNil(snap.neighbor(from: 2, direction: .right))
        XCTAssertNil(snap.neighbor(from: 2, direction: .up))
        XCTAssertNil(snap.neighbor(from: 2, direction: .down))
    }

    func testThreeHorizontalDisplaysChooseNearestNotFarthest() {
        let a = display(1, 0, 0, 1920, 1080)
        let b = display(2, 1920, 0, 1920, 1080)
        let c = display(3, 3840, 0, 1920, 1080)
        let snap = snapshot([a, b, c])

        XCTAssertEqual(snap.neighbor(from: 1, direction: .right)?.id, 2)
        XCTAssertEqual(snap.neighbor(from: 2, direction: .left)?.id, 1)
        XCTAssertEqual(snap.neighbor(from: 2, direction: .right)?.id, 3)
        XCTAssertEqual(snap.neighbor(from: 3, direction: .left)?.id, 2)
        XCTAssertNil(snap.neighbor(from: 1, direction: .left))
        XCTAssertNil(snap.neighbor(from: 3, direction: .right))
        for id: CGDirectDisplayID in [1, 2, 3] {
            XCTAssertNil(snap.neighbor(from: id, direction: .up))
            XCTAssertNil(snap.neighbor(from: id, direction: .down))
        }
    }

    func testVerticalStackedDisplaysWithHorizontalOffset() {
        let top = display(1, 200, -1440, 2560, 1440)
        let bottom = display(2, 0, 0, 1920, 1080)
        let snap = snapshot([top, bottom])

        XCTAssertEqual(snap.neighbor(from: 2, direction: .up)?.id, 1)
        XCTAssertEqual(snap.neighbor(from: 1, direction: .down)?.id, 2)
        XCTAssertNil(snap.neighbor(from: 1, direction: .up))
        XCTAssertNil(snap.neighbor(from: 2, direction: .down))
        XCTAssertNil(snap.neighbor(from: 1, direction: .left))
        XCTAssertNil(snap.neighbor(from: 2, direction: .right))
    }

    func testLShapedTopologyUsesProjectionOverlapToRejectDiagonalCorners() {
        let leftBottom = display(1, 0, 0, 1920, 1080)
        let rightBottom = display(2, 1920, 0, 1920, 1080)
        let rightTop = display(3, 1920, -1080, 1920, 1080)
        let snap = snapshot([leftBottom, rightBottom, rightTop])

        XCTAssertEqual(snap.neighbor(from: 1, direction: .right)?.id, 2)
        XCTAssertNil(snap.neighbor(from: 1, direction: .up), "Corner-only display must not be treated as directly above")
        XCTAssertEqual(snap.neighbor(from: 2, direction: .up)?.id, 3)
        XCTAssertEqual(snap.neighbor(from: 2, direction: .left)?.id, 1)
        XCTAssertNil(snap.neighbor(from: 2, direction: .right))
        XCTAssertEqual(snap.neighbor(from: 3, direction: .down)?.id, 2)
        XCTAssertNil(snap.neighbor(from: 3, direction: .left))
        XCTAssertNil(snap.neighbor(from: 3, direction: .right))
    }

    func testSingleDisplayAndUnknownDisplaySafelyReturnNil() {
        let only = display(1, 0, 0, 1440, 900)
        let snap = snapshot([only])
        for direction in CardinalDirection.allCases {
            XCTAssertNil(snap.neighbor(from: 1, direction: direction))
            XCTAssertNil(snap.neighbor(from: 99, direction: direction))
        }
        XCTAssertNil(DisplayNavigation.adjacentDisplay(from: only, in: [], direction: .left))
        XCTAssertEqual(DisplaySnapshot.empty.displays.count, 0)
    }

    // MARK: - 2. Relative proportional frame mapping

    func testSingleWindowRelativeMappingPreservesProportionalIntent() {
        let source = display(1, 0, 0, 1920, 1080, workInset: 25)
        let dest = display(2, 1920, 0, 2560, 1440, workInset: 20)
        let srcWork = source.workArea
        let dstWork = dest.workArea
        let frame = CGRect(
            x: srcWork.minX + srcWork.width * 0.25,
            y: srcWork.minY + srcWork.height * 0.5,
            width: srcWork.width * 0.5,
            height: srcWork.height * 0.5
        )
        let mapped = DisplayNavigation.mappedFrame(frame, from: source, to: dest)

        XCTAssertEqual(mapped.minX, (dstWork.minX + dstWork.width * 0.25).rounded())
        XCTAssertEqual(mapped.minY, (dstWork.minY + dstWork.height * 0.5).rounded())
        XCTAssertEqual(mapped.width, (dstWork.width * 0.5).rounded())
        XCTAssertEqual(mapped.height, (dstWork.height * 0.5).rounded())
        XCTAssertTrue(dstWork.contains(mapped))

        let normalized = DisplayNavigation.normalizedRect(of: frame, in: source)
        let restored = DisplayNavigation.resolvedFrame(for: normalized, in: source, minWidth: 120, minHeight: 80)
        XCTAssertLessThanOrEqual(abs(restored.minX - frame.minX), 1)
        XCTAssertLessThanOrEqual(abs(restored.minY - frame.minY), 1)
        XCTAssertLessThanOrEqual(abs(restored.width - frame.width), 1)
        XCTAssertLessThanOrEqual(abs(restored.height - frame.height), 1)
        XCTAssertTrue(srcWork.contains(restored))
    }

    func testMappingClampsOverflowAndOversizedWindowsIntoSmallerDisplay() {
        let source = display(1, 0, 0, 1920, 1080, workInset: 10)
        let dest = display(2, 1920, 0, 1280, 720, workInset: 12)

        // Mostly off-screen to the bottom-right on the source display.
        let overflow = CGRect(x: source.workArea.maxX - 300, y: source.workArea.maxY - 150, width: 900, height: 700)
        let mappedOverflow = DisplayNavigation.mappedFrame(overflow, from: source, to: dest)
        XCTAssertGreaterThanOrEqual(mappedOverflow.minX, dest.workArea.minX)
        XCTAssertGreaterThanOrEqual(mappedOverflow.minY, dest.workArea.minY)
        XCTAssertLessThanOrEqual(mappedOverflow.maxX, dest.workArea.maxX + 0.5)
        XCTAssertLessThanOrEqual(mappedOverflow.maxY, dest.workArea.maxY + 0.5)
        XCTAssertLessThanOrEqual(mappedOverflow.width, dest.workArea.width)
        XCTAssertLessThanOrEqual(mappedOverflow.height, dest.workArea.height)

        // Larger than target display: never exceed target workArea.
        let huge = CGRect(x: source.workArea.minX - 100, y: source.workArea.minY - 100, width: 4000, height: 3000)
        let mappedHuge = DisplayNavigation.mappedFrame(huge, from: source, to: dest)
        XCTAssertEqual(mappedHuge.width, dest.workArea.width)
        XCTAssertEqual(mappedHuge.height, dest.workArea.height)
        XCTAssertEqual(mappedHuge.origin, dest.workArea.origin)

        // Tiny target display still clamps safely without negative/overflowing frames.
        let tiny = display(3, 3200, 0, 180, 140)
        let mappedTiny = DisplayNavigation.mappedFrame(overflow, from: source, to: tiny)
        XCTAssertLessThanOrEqual(mappedTiny.width, tiny.workArea.width)
        XCTAssertLessThanOrEqual(mappedTiny.height, tiny.workArea.height)
        XCTAssertTrue(tiny.workArea.contains(mappedTiny))
    }

    func testPlanMoveWindowUsesPhysicalDirectionAndReturnsNilWhenNoDisplay() {
        let left = display(1, 0, 0, 1920, 1080, workInset: 25)
        let right = display(2, 1920, 0, 2560, 1440, workInset: 25)
        let snap = snapshot([left, right])
        let frame = CGRect(x: left.workArea.midX - 300, y: left.workArea.midY - 200, width: 600, height: 400)
        let win = window(10, frame: frame, displayID: left.id)

        let plan = DisplayNavigation.planMoveWindow(win, displays: snap, direction: .right)
        XCTAssertNotNil(plan)
        XCTAssertEqual(plan?.generation, snap.generation)
        XCTAssertEqual(plan?.placements.count, 1)
        XCTAssertEqual(plan?.placements.first?.windowID, win.id)
        XCTAssertEqual(plan?.placements.first?.targetDisplayID, right.id)
        let expected = DisplayNavigation.mappedFrame(frame, from: left, to: right)
        XCTAssertEqual(plan?.placements.first?.targetFrame, expected)

        XCTAssertNil(DisplayNavigation.planMoveWindow(win, displays: snap, direction: .left))
        XCTAssertNil(DisplayNavigation.planMoveWindow(win, displays: snap, direction: .up))
    }

    // MARK: - 3. Whole-screen batch migration and swap

    func testBatchMoveOnlyMovesStandardVisibleWindowsOnSourceScreen() {
        let a = display(1, 0, 0, 1920, 1080, workInset: 20)
        let b = display(2, 1920, 0, 2560, 1440, workInset: 20)
        let c = display(3, 4480, 0, 1920, 1080, workInset: 20)
        let snap = snapshot([a, b, c])

        let a1 = window(1, frame: CGRect(x: 50, y: 60, width: 700, height: 500), displayID: a.id)
        let a2 = window(2, frame: CGRect(x: 900, y: 120, width: 640, height: 480), displayID: a.id)
        let minimized = window(3, frame: CGRect(x: 100, y: 100, width: 400, height: 300), displayID: a.id,
                               state: WindowState(isMinimized: true, isVisible: false))
        let fullscreen = window(4, frame: a.bounds, displayID: a.id,
                                state: WindowState(isFullscreen: true))
        let onB = window(5, frame: CGRect(x: 2100, y: 100, width: 500, height: 400), displayID: b.id)
        let all = [a1, a2, minimized, fullscreen, onB]

        let moveRight = DisplayNavigation.planMoveScreenWindows(all, from: a.id, direction: .right, displays: snap)
        XCTAssertEqual(moveRight?.placements.map(\.windowID), [a1.id, a2.id])
        XCTAssertTrue(moveRight?.placements.allSatisfy { $0.targetDisplayID == b.id } == true)
        XCTAssertEqual(moveRight?.placements.first?.targetFrame,
                       DisplayNavigation.mappedFrame(a1.frame!, from: a, to: b))
        XCTAssertNil(DisplayNavigation.planMoveScreenWindows(all, from: a.id, direction: .left, displays: snap))
        let moveLeft = DisplayNavigation.planMoveScreenWindows(all, from: b.id, direction: .left, displays: snap)
        XCTAssertEqual(moveLeft?.placements.map(\.windowID), [onB.id])
        XCTAssertTrue(moveLeft?.placements.allSatisfy { $0.targetDisplayID == a.id } == true)
        XCTAssertNil(DisplayNavigation.planMoveScreenWindows(all, from: c.id, direction: .right, displays: snap))

        // Empty source display has no plan.
        let empty = window(9, frame: CGRect(x: b.bounds.minX + 100, y: 100, width: 400, height: 300), displayID: b.id)
        let emptyPlan = DisplayNavigation.planMoveWindows([empty], from: a, to: b, generation: snap.generation)
        XCTAssertNil(emptyPlan)
    }

    func testSwapDisplaysWindowsPreservesRelativeFramesBothWays() {
        let a = display(1, 0, 0, 1920, 1080, workInset: 20)
        let b = display(2, 1920, 0, 2560, 1440, workInset: 20)
        let c = display(3, 4480, 0, 1920, 1080, workInset: 20)
        let snap = snapshot([a, b, c])

        let a1 = window(1, frame: CGRect(x: 100, y: 100, width: 800, height: 600), displayID: a.id)
        let a2 = window(2, frame: CGRect(x: 1000, y: 200, width: 500, height: 400), displayID: a.id)
        let b1 = window(3, frame: CGRect(x: 2000, y: 100, width: 900, height: 700), displayID: b.id)
        let c1 = window(4, frame: CGRect(x: 4600, y: 100, width: 600, height: 500), displayID: c.id)
        let all = [a1, a2, b1, c1]

        let swapPlan = DisplayNavigation.planSwapDisplaysWindows(all, between: a.id, and: b.id, displays: snap)
        XCTAssertEqual(swapPlan?.placements.count, 3)
        for placement in swapPlan?.placements ?? [] {
            if placement.windowID == a1.id || placement.windowID == a2.id {
                XCTAssertEqual(placement.targetDisplayID, b.id)
                let source = placement.windowID == a1.id ? a1 : a2
                XCTAssertEqual(placement.targetFrame,
                               DisplayNavigation.mappedFrame(source.frame!, from: a, to: b))
            } else {
                XCTAssertEqual(placement.windowID, b1.id)
                XCTAssertEqual(placement.targetDisplayID, a.id)
                XCTAssertEqual(placement.targetFrame,
                               DisplayNavigation.mappedFrame(b1.frame!, from: b, to: a))
            }
        }
        XCTAssertFalse(swapPlan?.placements.contains(where: { $0.windowID == c1.id }) == true)

        let withNext = DisplayNavigation.planSwapWithNextDisplay(all, from: a.id, displays: snap)
        XCTAssertEqual(withNext?.placements.count, 3)
        XCTAssertEqual(withNext?.generation, snap.generation)
        XCTAssertNil(DisplayNavigation.planSwapDisplaysWindows(all, between: a.id, and: a.id, displays: snap))
        XCTAssertNil(DisplayNavigation.planSwapWithNextDisplay(all, from: a.id, displays: snapshot([a])))
        XCTAssertNil(DisplayNavigation.planSwapDisplaysWindows([], between: a.id, and: b.id, displays: snap))
    }

    // MARK: - 4. Toggle gating, legacy JSON compatibility, rollout & zero conflict

    func testDisplayShortcutMasterSwitchGatesAllDisplayActions() {
        var config = VeloConfiguration()
        XCTAssertTrue(config.displayShortcutsEnabled)
        XCTAssertTrue(config.warpCursorOnDisplayFocus)
        for action in ShortcutActionID.displayShortcutActions {
            XCTAssertTrue(config.shortcutEnabled(action), "Expected default enabled: \(action)")
        }

        config.displayShortcutsEnabled = false
        for action in ShortcutActionID.displayShortcutActions {
            XCTAssertFalse(config.shortcutEnabled(action), "Master off must gate: \(action)")
        }
        // Unrelated action is unaffected.
        XCTAssertTrue(config.shortcutEnabled(.leftHalf))

        config.displayShortcutsEnabled = true
        for action in ShortcutActionID.displayShortcutActions {
            XCTAssertTrue(config.shortcutEnabled(action))
        }
    }

    func testPerShortcutToggleClearsAndRestoresDefaultsIndependently() {
        var config = VeloConfiguration()
        let action = ShortcutActionID.moveWindowDisplayLeft
        let defaultBinding = VeloConfiguration.defaultShortcuts()[action.rawValue]
        XCTAssertNotNil(defaultBinding)

        config.setShortcutEnabled(false, for: action)
        XCTAssertFalse(config.shortcutEnabled(action))
        XCTAssertFalse(config.isShortcutIndividuallyEnabled(action))
        XCTAssertTrue(config.shortcutEnabled(.moveWindowDisplayRight))

        config.setShortcutEnabled(true, for: action)
        XCTAssertTrue(config.shortcutEnabled(action))
        XCTAssertEqual(config.shortcuts[action.rawValue], defaultBinding)

        config.assignShortcut(nil, to: action)
        XCTAssertNil(config.shortcuts[action.rawValue])
        XCTAssertFalse(config.shortcutEnabled(action))

        config.setShortcutEnabled(true, for: action)
        XCTAssertTrue(config.shortcutEnabled(action))
        XCTAssertNotNil(config.shortcuts[action.rawValue])
    }

    func testLegacyJSONMissingNewFieldsDecodesWithSafeDefaults() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(VeloConfiguration())) as? [String: Any]
        )
        object.removeValue(forKey: "displayShortcutsEnabledFlag")
        object.removeValue(forKey: "warpCursorOnDisplayFocusFlag")
        object.removeValue(forKey: "disabledShortcutsFlag")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(VeloConfiguration.self, from: legacyData)
        XCTAssertTrue(decoded.displayShortcutsEnabled)
        XCTAssertTrue(decoded.warpCursorOnDisplayFocus)
        XCTAssertTrue(decoded.disabledShortcuts.isEmpty)

        var configured = VeloConfiguration()
        configured.displayShortcutsEnabled = false
        configured.warpCursorOnDisplayFocus = false
        configured.setShortcutEnabled(false, for: .focusDisplayLeft)
        let roundTrip = try JSONDecoder().decode(VeloConfiguration.self, from: JSONEncoder().encode(configured))
        XCTAssertFalse(roundTrip.displayShortcutsEnabled)
        XCTAssertFalse(roundTrip.warpCursorOnDisplayFocus)
        XCTAssertFalse(roundTrip.shortcutEnabled(.focusDisplayLeft))
        XCTAssertEqual(roundTrip, configured)
    }

    func testUpgradeFromPreMeetingAndMeetingVersionsPreservesCustomBindings() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        let bindings = VeloConfiguration.defaultShortcuts()
        var old = VeloConfiguration()
        old.power.stash = true
        for action in ShortcutActionID.displayShortcutActions { old.shortcuts[action.rawValue] = nil }
        old.shortcuts["firstThird"] = bindings["moveWindowDisplayLeft"]
        old.shortcuts["centerThird"] = bindings["moveWindowDisplayUp"]
        old.shortcuts["lastThird"] = bindings["moveWindowDisplayRight"]
        old.shortcuts["closeWindow"] = bindings["focusDisplayDown"]
        old.shortcuts["toggleSafeMode"] = nil
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["hasDisplayShortcuts"] = nil
        for preMeeting in [false, true] {
            if preMeeting { json["hasMeetingShortcuts"] = nil }
            try store.importJSON(JSONSerialization.data(withJSONObject: json))
            let config = store.config
            XCTAssertTrue(config.power.stash)
            XCTAssertTrue(config.power.snapGroups)
            XCTAssertTrue(config.displayShortcutsEnabled)
            XCTAssertEqual(config.shortcuts["toggleSafeMode"] != nil, preMeeting)
            XCTAssertNil(config.shortcuts["focusDisplayDown"])
            XCTAssertEqual(config.shortcuts["closeWindow"], bindings["focusDisplayDown"])
            for action in ShortcutActionID.displayShortcutActions where action != .focusDisplayDown {
                XCTAssertEqual(config.shortcuts[action.rawValue], bindings[action.rawValue])
            }
            for key in ["firstThird", "centerThird", "lastThird"] {
                XCTAssertEqual(config.shortcuts[key], bindings[key])
            }
            XCTAssertEqual(Set(config.shortcuts.values).count, config.shortcuts.count)
            store.update { $0.assignShortcut(nil, to: .moveWindowDisplayLeft) }
            try store.importJSON(store.exportJSON())
            XCTAssertNil(store.config.shortcuts["moveWindowDisplayLeft"])
        }
    }

    func testDefaultShortcutsHaveZeroConflictsAndRequiredPhysicalBindings() throws {
        let defaults = VeloConfiguration.defaultShortcuts()
        let bindings = Array(defaults.values)
        XCTAssertEqual(bindings.count, Set(bindings).count, "Duplicate default shortcut bindings found")

        let shiftCtrlOpt: InputModifiers = [.shift, .control, .option]
        XCTAssertEqual(defaults[ShortcutActionID.moveWindowDisplayLeft.rawValue],
                       ShortcutBinding(keyCode: 0x7B, modifiers: shiftCtrlOpt))
        XCTAssertEqual(defaults[ShortcutActionID.moveWindowDisplayRight.rawValue],
                       ShortcutBinding(keyCode: 0x7C, modifiers: shiftCtrlOpt))
        XCTAssertEqual(defaults[ShortcutActionID.moveWindowDisplayUp.rawValue],
                       ShortcutBinding(keyCode: 0x7E, modifiers: shiftCtrlOpt))
        XCTAssertEqual(defaults[ShortcutActionID.moveWindowDisplayDown.rawValue],
                       ShortcutBinding(keyCode: 0x7D, modifiers: shiftCtrlOpt))
        for action in ShortcutActionID.displayShortcutActions {
            XCTAssertNotNil(defaults[action.rawValue], "Missing default for \(action)")
        }
        // Thirds were remapped off ⇧⌃⌥ + arrows to keep physical display moves conflict-free.
        XCTAssertNotEqual(defaults[ShortcutActionID.firstThird.rawValue],
                          defaults[ShortcutActionID.moveWindowDisplayLeft.rawValue])

        let suite = "VeloCoreTests.DisplayNavigation.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { userDefaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: userDefaults)
        for action in ShortcutActionID.allCases {
            guard let binding = defaults[action.rawValue] else { continue }
            XCTAssertNil(store.conflictingAction(for: binding, excluding: action),
                         "Default binding for \(action) conflicts with another action")
        }
        for action in ShortcutActionID.displayShortcutActions {
            XCTAssertNil(defaults[action.rawValue].flatMap {
                store.conflictingAction(for: $0, excluding: action)
            })
        }
    }

    func testTapPolicyGatesDisplayHotkeysAndTapPathStaysTransparent() {
        let disabledPolicy = TapPolicy(displayShortcutsEnabled: false)
        XCTAssertFalse(disabledPolicy.displayShortcutsEnabled)
        let enabledPolicy = TapPolicy(displayShortcutsEnabled: true)
        XCTAssertTrue(enabledPolicy.displayShortcutsEnabled)
        XCTAssertTrue(TapPolicy().displayShortcutsEnabled)

        let ring = SPSCRingBuffer<TapIntent>(capacity: 16)
        var output = TapOutput(ring: ring, motionBox: TripleBuffer(initial: CoalescedMotion()))
        var state = TapState()
        let chord = InputSample(
            timestamp: 1,
            kind: .keyDown,
            keyCode: EventRouter.kVK_LeftArrow,
            modifiers: [.shift, .control, .option]
        )
        XCTAssertEqual(EventRouter.route(sample: chord, policy: disabledPolicy, state: &state, output: &output), .pass)
        XCTAssertEqual(EventRouter.route(sample: chord, policy: enabledPolicy, state: &state, output: &output), .pass)
        XCTAssertNil(ring.pop())
    }

    func testWorkspacePreviousAndNextCycleSafely() {
        let profiles = ["A", "B", "C"].map {
            WorkspaceProfile(name: $0, layouts: [], island: .standard, focusApp: "", hideApps: "", mode: "")
        }
        XCTAssertEqual(WorkspaceProfile.next(after: "A", in: profiles)?.name, "B")
        XCTAssertEqual(WorkspaceProfile.next(after: "C", in: profiles)?.name, "A")
        XCTAssertEqual(WorkspaceProfile.next(after: nil, in: profiles)?.name, "A")
        XCTAssertEqual(WorkspaceProfile.previous(after: "A", in: profiles)?.name, "C")
        XCTAssertEqual(WorkspaceProfile.previous(after: "B", in: profiles)?.name, "A")
        XCTAssertEqual(WorkspaceProfile.previous(after: nil, in: profiles)?.name, "C")
        XCTAssertNil(WorkspaceProfile.next(after: "A", in: []))
        XCTAssertNil(WorkspaceProfile.previous(after: "A", in: []))
    }
}
