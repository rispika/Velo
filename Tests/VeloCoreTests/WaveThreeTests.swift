import Foundation
import XCTest
import VeloCore

final class WaveThreeTests: XCTestCase {
    private let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
    private func screen(_ edge: DockEdge = .bottom) -> DisplayInfo {
        DisplayInfo(id: 1, uuid: "main", bounds: area, visibleFrame: area,
                    workArea: area, safeFrame: area, dockEdge: edge)
    }
    private var displays: DisplaySnapshot {
        DisplaySnapshot(generation: 1, primaryID: 1, appKitFlipY: 800, displays: [screen()])
    }
    private func window(_ id: UInt32, _ rect: CGRect) -> WindowDescriptor {
        WindowDescriptor(id: WindowID(cgWindowID: id, pid: 12), owner: AppInstanceID(pid: 12, bundleID: "editor"),
                         cgID: id, frame: rect, displayID: 1)
    }

    func testConnectedTilesCloseDragAndDissolve() throws {
        for layouts: [LayoutID] in [[.leftHalf, .rightHalf], [.firstThird, .centerThird, .lastThird],
                                   [.topLeftQuarter, .bottomLeftQuarter, .topRightQuarter, .bottomRightQuarter]] {
            var graph = SnapGroups()
            let windows = layouts.enumerated().map {
                window(UInt32($0.offset + 1), $0.element.normalizedRect.resolved(in: area, gap: 8))
            }
            for w in windows {
                graph.reconcile(live: windows, placed: [w.id], displays: displays, gap: 8)
            }
            let group = try XCTUnwrap(graph.group(for: windows[0].id))
            XCTAssertEqual(group.members.count, windows.count)
            XCTAssertEqual(group.screen, "main")
            XCTAssertEqual(group.commands(selected: windows[0].id, minimize: false).last, .focus(windows[0].id))
            XCTAssertEqual(group.commands(selected: windows[0].id, minimize: true), windows.map { .minimize($0.id) })
            var manual = graph
            manual.dissolve(windows[0].id)
            manual.reconcile(live: windows, placed: [], displays: displays, gap: 8)
            XCTAssertTrue(manual.tracked.isEmpty)
            graph.reconcile(live: Array(windows.dropLast()), placed: [], displays: displays, gap: 8)
            XCTAssertNil(graph.group(for: windows.last!.id))
            if windows.count == 2 { XCTAssertTrue(graph.groups.isEmpty) }
            graph.reconcile(live: [window(1, area)], placed: [], displays: displays, gap: 8)
            XCTAssertTrue(graph.tracked.isEmpty)
        }
    }

    func testDividerProfileRoundTripAndExactMembership() throws {
        var graph = SnapGroups()
        let pair = [window(1, CGRect(x: 0, y: 0, width: 720, height: 800)),
                    window(2, CGRect(x: 720, y: 0, width: 480, height: 800))]
        graph.reconcile(live: pair, placed: Set(pair.map(\.id)), displays: displays, gap: 0)
        let group = try XCTUnwrap(graph.groups.first)
        let data = try JSONEncoder().encode(group.profile(on: displays))
        let profile = try JSONDecoder().decode(DisplayProfile.self, from: data)
        let reset = [window(1, LayoutID.leftHalf.normalizedRect.resolved(in: area, gap: 0)),
                     window(2, LayoutID.rightHalf.normalizedRect.resolved(in: area, gap: 0))]
        graph.reconcile(live: reset, placed: Set(reset.map(\.id)), displays: displays, gap: 0)
        XCTAssertEqual(graph.groups.first?.restore(profile, on: displays)?.placements.first?.targetFrame.width, 720)
        let other = [pair[0], window(3, pair[1].frame!)]
        graph.reconcile(live: other, placed: Set(other.map(\.id)), displays: displays, gap: 0)
        XCTAssertNil(graph.groups.first?.restore(profile, on: displays))
    }

    func testWorkspaceSwitchAndRoute() throws {
        let layout = DisplayProfile(name: "Wide", displays: displays, windows: [window(1, area)])
        let profiles = ["Deep Work", "Play"].map {
            WorkspaceProfile(name: $0, layouts: [layout], island: .wide, focusApp: "code",
                             hideApps: "chat, code, browser", mode: "")
        }
        XCTAssertEqual(WorkspaceProfile.next(after: nil, in: profiles), profiles.first)
        XCTAssertEqual(WorkspaceProfile.next(after: "Play", in: profiles), profiles.first)
        XCTAssertEqual(WorkspaceProfile.next(after: "Deep Work", in: profiles), profiles.last)
        XCTAssertEqual(profiles[0].hideApps, ["chat", "browser"])
        XCTAssertEqual(profiles[0].layout(for: displays), layout)
        XCTAssertNil(profiles[0].layout(for: .empty))
        XCTAssertEqual(VeloRoute(URL(string: "velo://workspace/Deep%20Work")!), .workspace("Deep Work"))
        for path in ["", "a/b", "a%2Fb", "x?query", "%20", "%0A"] {
            XCTAssertNil(VeloRoute(URL(string: "velo://workspace/" + path)!))
        }
    }

    func testFocusTransitionsDegradeWithoutRepeating() {
        let profiles = [WorkspaceProfile(name: "Code", layouts: [], island: .combined, focusApp: "",
                                         hideApps: "", mode: "Work")]
        var mapping = FocusMapping()
        let active = Data(#"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.focus.work"}}]}]}"#.utf8)
        XCTAssertNil(mapping.changed(nil, profiles: profiles))
        XCTAssertEqual(mapping.changed(active, profiles: profiles), "Code")
        XCTAssertNil(mapping.changed(Data("invalid".utf8), profiles: profiles))
        XCTAssertNil(mapping.changed(active, profiles: profiles))
        XCTAssertNil(mapping.changed(Data(#"{"data":[{"storeAssertionRecords":[]}]}"#.utf8), profiles: profiles))
        XCTAssertEqual(mapping.changed(active, profiles: profiles), "Code")
    }

    func testRingSectorsAndBackgroundTarget() {
        for sector in RingSector.allCases {
            let angle = Double(sector.rawValue) * .pi / 4
            XCTAssertEqual(RingSector.select(from: .zero, to: CGPoint(x: 70 * cos(angle), y: 70 * sin(angle))), sector)
        }
        XCTAssertNil(RingSector.select(from: .zero, to: CGPoint(x: 10, y: 10)))
        XCTAssertEqual(RingSector.nextDisplay.action, .moveDisplayOffset(1))
        XCTAssertEqual(RingSector.top.action, .layout(.topHalf, allowCycle: false))
        let windows = [window(1, area.offsetBy(dx: 500, dy: 0)), window(2, area)]
        XCTAssertEqual(RingSector.target(at: .zero, windows: windows), windows.last)
        XCTAssertNil(RingSector.target(at: CGPoint(x: -2, y: 0), windows: windows))
    }

    func testRingOwnershipAndCancellation() {
        let queue = SPSCRingBuffer<TapIntent>(capacity: 16)
        var output = TapOutput(ring: queue, motionBox: TripleBuffer(initial: CoalescedMotion()))
        var state = TapState(), policy = TapPolicy()
        func route(_ kind: InputEventKind, _ modifiers: InputModifiers = []) -> TapDisposition {
            EventRouter.route(sample: InputSample(timestamp: 1, kind: kind, keyCode: 97, modifiers: modifiers),
                              policy: policy, state: &state, output: &output)
        }
        XCTAssertEqual(route(.keyDown), .pass)
        policy.ringKey = .f6
        XCTAssertEqual(route(.keyDown, .command), .pass)
        XCTAssertEqual(route(.keyDown), .consume)
        XCTAssertEqual(queue.pop(), .ringBegin(.zero, 0))
        XCTAssertEqual(route(.keyUp), .consume)
        XCTAssertEqual(queue.pop(), .ringEnd(.zero, 0))
        XCTAssertEqual(route(.keyDown), .consume)
        _ = queue.pop()
        XCTAssertEqual(route(.leftMouseDown), .pass)
        XCTAssertEqual(queue.pop(), .ringEnd(nil, 0))
        XCTAssertEqual(route(.keyUp), .consume)
        XCTAssertEqual(route(.keyDown), .pass)
        state.resetActiveSessions()
        XCTAssertEqual(state.heldRing, .off)
    }

    func testDockVelocityThrottleReverseAndSideEdges() {
        var prediction = DockPrediction()
        func motion(_ t: Double, _ x: CGFloat, _ y: CGFloat) -> CoalescedMotion {
            CoalescedMotion(location: CGPoint(x: x, y: y), timestamp: t)
        }
        XCTAssertEqual(prediction.sample(motion(1, 300, 500), on: screen()), .cancel)
        XCTAssertEqual(prediction.sample(motion(1.05, 300, 620), on: screen()), .warm(CGPoint(x: 300, y: 774)))
        XCTAssertEqual(prediction.sample(motion(1.1, 300, 700), on: screen()), .keep)
        XCTAssertEqual(prediction.sample(motion(1.13, 300, 650), on: screen()), .cancel)
        XCTAssertEqual(prediction.sample(motion(1.16, 300, 656), on: screen()), .cancel)
        _ = prediction.sample(motion(2, 200, 100), on: screen(.left))
        XCTAssertEqual(prediction.sample(motion(2.05, 100, 100), on: screen(.left)), .warm(CGPoint(x: 26, y: 100)))
        _ = prediction.sample(motion(3, 1000, 100), on: screen(.right))
        XCTAssertEqual(prediction.sample(motion(3.05, 1100, 100), on: screen(.right)), .warm(CGPoint(x: 1174, y: 100)))
    }
}
