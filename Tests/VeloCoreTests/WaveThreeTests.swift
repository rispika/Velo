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

    func testSpaceSwitchKeepsDormantTilesOutOfActiveGraph() {
        var graph = SnapGroups()
        let left = CGRect(x: 0, y: 0, width: 600, height: 800)
        let right = left.offsetBy(dx: 600, dy: 0)
        let first = [window(1, left), window(2, right)]
        let second = [window(3, left), window(4, right)]
        let a = Set(first.map(\.id)), b = Set(second.map(\.id))
        graph.reconcile(live: first, placed: a, displays: displays, gap: 0)
        graph.reconcile(live: first + second, placed: b, displays: displays, gap: 0, offSpace: a)
        XCTAssertEqual(graph.tracked.count, 4)
        XCTAssertEqual(graph.groups.flatMap { $0.members.map(\.id) }, second.map(\.id))
        graph.reconcile(live: first + second, placed: [], displays: displays, gap: 0, offSpace: b)
        XCTAssertEqual(graph.groups.flatMap { $0.members.map(\.id) }, first.map(\.id))
        graph.reconcile(live: first, placed: [], displays: displays, gap: 0, offSpace: [first[0].id])
        XCTAssertTrue(graph.groups.isEmpty)
    }

    func testSeamResizeKeepsFirstDescriptorForDuplicateWindowID() throws {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 800)
        let left = window(1, rect)
        let right = window(2, rect.offsetBy(dx: 600, dy: 0))
        let duplicate = window(1, rect.offsetBy(dx: 100, dy: 0))
        let seam = TileSeam(id: "s", displayID: 1, kind: .vertical(x: 600, yRange: 0...800),
                            leftOrTopWindows: [left.id], rightOrBottomWindows: [right.id])
        func resize(_ windows: [WindowDescriptor]) throws -> [WindowPlacement] {
            try XCTUnwrap(SnapPlanner.planSeamResize(seam: seam, delta: CGVector(dx: 50, dy: 0),
                windows: windows, displays: displays, gap: 0)).placements
        }
        let expected = try resize([left, right])
        XCTAssertEqual(expected.count, 2)
        XCTAssertEqual(try resize([left, duplicate, right]), expected)
        XCTAssertEqual(try resize([left, right, duplicate]), expected)
    }

    func testSeamBoundsAndFlushHandles() throws {
        for x in [true, false] {
            let first = CGRect(x: 0, y: 0, width: 400, height: 400)
            let pair = [window(1, first), window(2, first.offsetBy(dx: x ? 400 : 0, dy: x ? 0 : 400))]
            let kind: SeamKind = x ? .vertical(x: 400, yRange: 0...400) : .horizontal(y: 400, xRange: 0...400)
            let seam = TileSeam(id: "s", displayID: 1, kind: kind,
                                leftOrTopWindows: [pair[0].id], rightOrBottomWindows: [pair[1].id])
            let grip = seam.handleRect(anchor: CGPoint(x: 400, y: 400), gap: 0)
            XCTAssertEqual(x ? grip.width : grip.height, 10)
            let delta = CGVector(dx: 999, dy: 999)
            let plan = try XCTUnwrap(SnapPlanner.planSeamResize(seam: seam, delta: delta,
                windows: pair, displays: displays, gap: 8))
            let f = plan.placements[1].targetFrame
            XCTAssertEqual(x ? f.maxX : f.maxY, 800)
            XCTAssertEqual(x ? f.width : f.height, 240)
            XCTAssertNil(SnapPlanner.planSeamResize(seam: seam, delta: delta,
                windows: pair, displays: displays, gap: 8, minPaneSize: 400))
        }
        let center = CGPoint(x: 400, y: 400)
        let side: CGFloat = 400
        let quad: [WindowDescriptor] = (0..<4).map { (i: Int) -> WindowDescriptor in
            let x = CGFloat(i % 2) * side
            let y = CGFloat(i / 2) * side
            let frame = CGRect(x: x, y: y, width: side, height: side)
            return window(UInt32(i + 1), frame)
        }
        let cross = TileSeam(id: "q", displayID: 1, kind: .intersection(center: center),
                             leftOrTopWindows: [], rightOrBottomWindows: [], quadWindows: quad.map(\.id))
        XCTAssertEqual(cross.handleRect(anchor: center, gap: 0), CGRect(x: 394, y: 394, width: 12, height: 12))
        let plan = try XCTUnwrap(SnapPlanner.planSeamResize(seam: cross, delta: CGVector(dx: 999, dy: 999),
            windows: quad, displays: displays, gap: 8))
        XCTAssertEqual(plan.placements[3].targetFrame, CGRect(x: 560, y: 560, width: 240, height: 240))
    }

    func testOuterDockEdgesAndAutoHide() {
        for edge in [DockEdge.left, .right] {
            let frame = area.offsetBy(dx: edge == .left ? -1200 : 1200, dy: 10)
            let other = DisplayInfo(id: 2, uuid: "other", bounds: frame, visibleFrame: frame,
                                    workArea: frame, safeFrame: frame, dockEdge: edge)
            let snap = DisplaySnapshot(generation: 1, primaryID: 1, appKitFlipY: 800, displays: [screen(edge), other])
            XCTAssertNil(snap.dockHoverZone(for: screen(edge), hiddenTileSize: nil))
            XCTAssertEqual(snap.dockHoverZone(for: other, hiddenTileSize: 128)?.width, 156)
        }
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
