import CoreGraphics
import Foundation
import XCTest
import VeloCore

final class VeloCoreTests: XCTestCase {

    func testSystemLanguageUsesFirstSupportedPreference() {
        XCTAssertEqual(VeloLanguage.system.resolved(preferredLanguages: ["fr", "zh-CN"]), .simplifiedChinese)
        XCTAssertEqual(VeloLanguage.system.resolved(preferredLanguages: ["en-GB", "zh-CN"]), .english)
        XCTAssertEqual(VeloLanguage.system.resolved(preferredLanguages: ["zh-Hant", "fr"]), .english)
    }

    func testManualLanguageOverridesSystemPreference() {
        XCTAssertEqual(VeloLanguage.english.resolved(preferredLanguages: ["zh-CN"]), .english)
        XCTAssertEqual(VeloLanguage.simplifiedChinese.resolved(preferredLanguages: ["en-GB"]), .simplifiedChinese)
    }

    // MARK: - Fixtures

    private func makeDualDisplayFixture() -> DisplaySnapshot {
        let primary = DisplayInfo(
            id: 1,
            uuid: "UUID-PRIMARY",
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 25, width: 1920, height: 985),
            workArea: CGRect(x: 0, y: 25, width: 1920, height: 985),
            safeFrame: CGRect(x: 0, y: 38, width: 1920, height: 1042),
            backingScale: 2.0,
            dockEdge: .bottom,
            stageManagerSide: .none,
            isPrimary: true
        )
        let upper = DisplayInfo(
            id: 2,
            uuid: "UUID-UPPER",
            bounds: CGRect(x: 240, y: -2560, width: 1440, height: 2560),
            visibleFrame: CGRect(x: 240, y: -2535, width: 1440, height: 2535),
            workArea: CGRect(x: 240, y: -2535, width: 1440, height: 2535),
            safeFrame: CGRect(x: 240, y: -2560, width: 1440, height: 2560),
            backingScale: 1.0,
            dockEdge: .bottom,
            stageManagerSide: .none,
            isPrimary: false
        )
        let right = DisplayInfo(
            id: 3,
            uuid: "UUID-RIGHT",
            bounds: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1920, y: 25, width: 2560, height: 1415),
            workArea: CGRect(x: 1920, y: 25, width: 2560, height: 1415),
            safeFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            backingScale: 2.0,
            dockEdge: .bottom,
            stageManagerSide: .none,
            isPrimary: false
        )
        return DisplaySnapshot(generation: 1, primaryID: 1, appKitFlipY: 1080, displays: [primary, upper, right])
    }

    private func makeWindow(
        id: UInt32, pid: pid_t = 100, frame: CGRect, displayID: CGDirectDisplayID = 1, state: WindowState = WindowState()
    ) -> WindowDescriptor {
        WindowDescriptor(
            id: WindowID(cgWindowID: id, pid: pid),
            owner: AppInstanceID(pid: pid, bundleID: "com.test.app\(pid)"),
            cgID: id,
            frame: frame,
            title: "Win \(id)",
            displayID: displayID,
            state: state
        )
    }

    // MARK: - 1. Geometry & Stage Manager

    func testQuartzAppKitRoundTripAcrossMultiDisplay() {
        let flipY: CGFloat = 1080
        let appKitUpper = CGRect(x: 240, y: 1080, width: 1440, height: 2560)
        let quartzUpper = ScreenGeometry.appKitToQuartz(appKitUpper, appKitFlipY: flipY)
        XCTAssertEqual(quartzUpper, CGRect(x: 240, y: -2560, width: 1440, height: 2560))
        XCTAssertEqual(ScreenGeometry.quartzToAppKit(quartzUpper, appKitFlipY: flipY), appKitUpper)
    }

    func testStageManagerInsetNeverDoubleCounts() {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visLeftDock = CGRect(x: 70, y: 25, width: 1850, height: 1055)
        let (work1, side1) = ScreenGeometry.computeWorkArea(
            bounds: bounds, visibleFrame: visLeftDock,
            respectStageManager: true, stageManagerEnabled: true, stageManagerStripHidden: false,
            dockEdge: .left, stripWidth: 172
        )
        XCTAssertEqual(side1, .right)
        XCTAssertEqual(work1.maxX, 1920 - 172)

        let visPreInset = CGRect(x: 100, y: 25, width: 1820, height: 985)
        let (work2, side2) = ScreenGeometry.computeWorkArea(
            bounds: bounds, visibleFrame: visPreInset,
            respectStageManager: true, stageManagerEnabled: true, stageManagerStripHidden: false,
            dockEdge: .bottom, stripWidth: 172
        )
        XCTAssertEqual(side2, .left)
        XCTAssertEqual(work2.minX, 172)
    }

    func testDirectionalDisplayNeighbor() {
        let snap = makeDualDisplayFixture()
        XCTAssertEqual(snap.neighbor(from: 1, direction: .up)?.id, 2)
        XCTAssertEqual(snap.neighbor(from: 1, direction: .right)?.id, 3)
        XCTAssertEqual(snap.neighbor(from: 2, direction: .down)?.id, 1)
    }

    func testSnapIslandCardGeometryAndLayouts() {
        let island = SnapIslandModel()
        XCTAssertEqual(island.bounds, CGRect(x: 0, y: 0, width: 636, height: 94))
        XCTAssertEqual(island.cards.map(\.category), [.halvesHorizontal, .quarters, .halvesVertical, .maximize, .thirds])
        XCTAssertEqual(island.cards.map { $0.zones.map(\.layout) }, [
            [.leftHalf, .rightHalf],
            [.topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter],
            [.topHalf, .bottomHalf],
            [.maximize], [.firstThird, .centerThird, .lastThird],
        ])
        XCTAssertEqual(island.cards.map(\.frame), [
            CGRect(x: 14, y: 12, width: 112, height: 70),
            CGRect(x: 138, y: 12, width: 112, height: 70),
            CGRect(x: 262, y: 12, width: 112, height: 70),
            CGRect(x: 386, y: 12, width: 112, height: 70),
            CGRect(x: 510, y: 12, width: 112, height: 70),
        ])
        for (index, card) in island.cards.enumerated() {
            XCTAssertEqual(card.innerBounds, card.frame.insetBy(dx: 5, dy: 5))
            for nextCard in island.cards.dropFirst(index + 1) {
                XCTAssertFalse(card.frame.intersects(nextCard.frame))
            }
            for (zoneIndex, zone) in card.zones.enumerated() {
                XCTAssertTrue(card.innerBounds.contains(zone.frame))
                for nextZone in card.zones.dropFirst(zoneIndex + 1) {
                    XCTAssertFalse(zone.frame.intersects(nextZone.frame))
                }
            }
        }
        XCTAssertEqual(island.cards[0].zones.map(\.frame), [
            CGRect(x: 19, y: 17, width: 49, height: 60),
            CGRect(x: 72, y: 17, width: 49, height: 60),
        ])
        XCTAssertEqual(island.cards[1].zones.map(\.frame), [
            CGRect(x: 143, y: 17, width: 49, height: 28),
            CGRect(x: 196, y: 17, width: 49, height: 28),
            CGRect(x: 143, y: 49, width: 49, height: 28),
            CGRect(x: 196, y: 49, width: 49, height: 28),
        ])
        XCTAssertEqual(island.cards[2].zones.map(\.frame), [
            CGRect(x: 267, y: 17, width: 102, height: 28),
            CGRect(x: 267, y: 49, width: 102, height: 28),
        ])
    }

    func testSnapIslandHitsEveryZoneCenter() {
        let island = SnapIslandModel()
        for zone in island.cards.flatMap(\.zones) {
            let center = CGPoint(x: zone.frame.midX, y: zone.frame.midY)
            XCTAssertEqual(island.hitTest(panelPoint: center), zone)
        }
    }

    func testSnapIslandSeamsResolveToNearestZone() {
        let island = SnapIslandModel()
        let samples: [(CGPoint, LayoutID)] = [
            (CGPoint(x: 68.5, y: 47), .leftHalf), (CGPoint(x: 71.5, y: 47), .rightHalf),
            (CGPoint(x: 192.5, y: 31), .topLeftQuarter), (CGPoint(x: 195.5, y: 31), .topRightQuarter),
            (CGPoint(x: 192.5, y: 63), .bottomLeftQuarter), (CGPoint(x: 195.5, y: 63), .bottomRightQuarter),
            (CGPoint(x: 167, y: 45.5), .topLeftQuarter), (CGPoint(x: 167, y: 48.5), .bottomLeftQuarter),
            (CGPoint(x: 220, y: 45.5), .topRightQuarter), (CGPoint(x: 220, y: 48.5), .bottomRightQuarter),
            (CGPoint(x: 194, y: 47), .topLeftQuarter),
            (CGPoint(x: 195.5, y: 48.5), .bottomRightQuarter),
            (CGPoint(x: 318, y: 45.5), .topHalf), (CGPoint(x: 318, y: 48.5), .bottomHalf),
        ]
        for (point, layout) in samples {
            XCTAssertEqual(island.hitTest(panelPoint: point)?.layout, layout, "Seam hit at \(point)")
        }
    }

    func testSnapIslandIgnoresPaddingBezelsAndInterCardGaps() {
        let island = SnapIslandModel()
        for point in [
            CGPoint(x: 132, y: 47), CGPoint(x: 256, y: 47),
            CGPoint(x: 70, y: 14), CGPoint(x: 16, y: 47),
            CGPoint(x: 10, y: 47), CGPoint(x: 194, y: 6), CGPoint(x: 318, y: 88),
            CGPoint(x: -1, y: 47), CGPoint(x: 389, y: 47), CGPoint(x: 194, y: 95),
        ] {
            XCTAssertNil(island.hitTest(panelPoint: point), "Unexpected hit at \(point)")
        }
    }

    func testSnapIslandCornerRadiiFollowTheBezelAndSeams() {
        let island = SnapIslandModel()
        XCTAssertEqual(SnapIslandModel.cardCornerRadius, 10)
        XCTAssertEqual(island.cards.flatMap(\.zones).map { zone in
            let radii = zone.cornerRadii
            return [radii.topLeft, radii.topRight, radii.bottomLeft, radii.bottomRight]
        }, [
            [6, 2.5, 6, 2.5], [2.5, 6, 2.5, 6],
            [6, 2.5, 2.5, 2.5], [2.5, 6, 2.5, 2.5],
            [2.5, 2.5, 6, 2.5], [2.5, 2.5, 2.5, 6],
            [6, 6, 2.5, 2.5], [2.5, 2.5, 6, 6],
            [6, 6, 6, 6], [6, 2.5, 6, 2.5], [2.5, 2.5, 2.5, 2.5], [2.5, 6, 2.5, 6],
        ])
    }

    func testMissionControlRequiresExposeLayerOrAccessibilityGroup() {
        let display = CGRect(x: 1728, y: 0, width: 2560, height: 1440)
        func isBackdrop(_ owner: String, _ layer: Int, _ frame: CGRect) -> Bool {
            MissionControlHitTesting.isBackdrop(ownerBundleID: owner, layer: layer, frame: frame, displayBounds: display)
        }
        XCTAssertFalse(isBackdrop("com.apple.dock", 20, display))
        XCTAssertFalse(isBackdrop("com.apple.dock", 19, display))
        XCTAssertFalse(isBackdrop("com.apple.WindowManager", -2_147_483_624, display))
        XCTAssertFalse(isBackdrop("com.apple.WindowManager", 18, CGRect(x: 1728, y: 0, width: 180, height: 1440)))
        XCTAssertFalse(isBackdrop("com.apple.notificationcenterui", 18, display))
        XCTAssertFalse(isBackdrop("com.apple.dock", 18, CGRect(x: 0, y: 0, width: 1728, height: 1117)))
        XCTAssertTrue(isBackdrop("com.apple.dock", 18, display))
        XCTAssertTrue(isBackdrop("com.apple.WindowManager", 18, display))

        for identifier in ["mc", "mc.display", "appexpose", "appexpose.display"] {
            XCTAssertTrue(MissionControlHitTesting.isSceneGroup(role: "AXGroup", identifier: identifier, subrole: nil))
        }
        for role in ["AXList", "AXMenu", "AXDockItem"] {
            XCTAssertFalse(MissionControlHitTesting.isSceneGroup(role: role, identifier: "mc", subrole: "AXExposeGroup"))
        }
        XCTAssertTrue(MissionControlHitTesting.isSceneGroup(role: "AXGroup", identifier: nil, subrole: "AXExposeGroup"))
        XCTAssertTrue(MissionControlHitTesting.isSceneGroup(role: "AXGroup", identifier: nil, subrole: "AXMissionControl"))
        XCTAssertFalse(MissionControlHitTesting.isSceneGroup(role: "AXGroup", identifier: "mc.spaces", subrole: nil))
        XCTAssertFalse(MissionControlHitTesting.isSceneGroup(role: "AXGroup", identifier: "StageManager", subrole: nil))
    }

    func testMissionControlMatchesThumbnailByIDOrUnambiguousGeometry() {
        let frame = CGRect(x: 200, y: 300, width: 420, height: 320)
        let point = CGPoint(x: 300, y: 400)
        let window = makeWindow(id: 1, frame: frame)
        let overlap = makeWindow(id: 2, frame: frame.offsetBy(dx: 4, dy: 4))
        let remote = makeWindow(id: 3, frame: frame.offsetBy(dx: 1600, dy: 0))
        let candidates = [overlap, window, remote]
        let exact = MissionControlHitTesting.Thumbnail(frame: frame, windowID: 1)
        let missing = MissionControlHitTesting.Thumbnail(frame: frame, windowID: 4)
        let geometric = MissionControlHitTesting.Thumbnail(frame: frame)
        XCTAssertEqual(MissionControlHitTesting.window(at: point, thumbnail: exact, candidates: candidates), window)
        XCTAssertNil(MissionControlHitTesting.window(at: point, thumbnail: missing, candidates: [window]))
        XCTAssertNil(MissionControlHitTesting.window(at: point, thumbnail: geometric, candidates: candidates))
        XCTAssertNil(MissionControlHitTesting.window(at: point, thumbnail: nil, candidates: candidates))
        XCTAssertEqual(MissionControlHitTesting.window(at: point, thumbnail: geometric, candidates: [window, remote]), window)
        let zoomed = MissionControlHitTesting.Thumbnail(frame: frame.insetBy(dx: 100, dy: 100), windowID: 1)
        XCTAssertEqual(MissionControlHitTesting.window(at: point, thumbnail: zoomed, candidates: candidates), window)
    }

    func testMissionControlCloseDiscOwnsOnlyItsClickSequence() {
        let ring = SPSCRingBuffer<TapIntent>(capacity: 64)
        let motion = TripleBuffer<CoalescedMotion>(initial: CoalescedMotion())
        var output = TapOutput(ring: ring, motionBox: motion)
        var state = TapState()
        let frame = CGRect(x: 200, y: 300, width: 24, height: 24)
        var policy = TapPolicy(missionControlActive: true, missionControlHasVerifiedTarget: true,
                               missionControlCloseButtonRect: frame, missionControlCloseButtonToken: 7)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let corner = frame.origin
        let down = InputSample(timestamp: 1, kind: .leftMouseDown, location: center)
        let drag = InputSample(timestamp: 2, kind: .leftMouseDragged, location: corner)
        let up = InputSample(timestamp: 3, kind: .leftMouseUp, location: corner)
        XCTAssertEqual(EventRouter.route(sample: down, policy: policy, state: &state, output: &output), .consume)
        XCTAssertEqual(EventRouter.route(sample: drag, policy: policy, state: &state, output: &output), .consume)
        policy.missionControlActive = false
        XCTAssertEqual(EventRouter.route(sample: up, policy: policy, state: &state, output: &output), .consume)
        var intents: [TapIntent] = []
        ring.drain { intents.append($0) }
        XCTAssertEqual(intents, [.missionControlCloseButton(location: center, targetToken: 7)])
        XCTAssertEqual(EventRouter.route(sample: down, policy: policy, state: &state, output: &output), .pass)

        policy.missionControlActive = true
        let outside = InputSample(timestamp: 4, kind: .leftMouseDown, location: corner)
        XCTAssertEqual(EventRouter.route(sample: outside, policy: policy, state: &state, output: &output), .pass)
    }

    // MARK: - 2. Layouts, Single Shared Seam Gap, Cycling, Tiling & Reflow

    func testAllLayoutsResolveCleanlyAndSharedSeamGapIsExact() {
        let work = CGRect(x: 0, y: 25, width: 1920, height: 985)
        let gap: CGFloat = 10

        for layout in LayoutID.allCases {
            let rect = layout.normalizedRect.resolved(in: work, gap: gap)
            XCTAssertGreaterThanOrEqual(rect.width, 120)
            XCTAssertGreaterThanOrEqual(rect.height, 80)
            XCTAssertTrue(work.insetBy(dx: -1, dy: -1).contains(rect))
        }

        let left = LayoutID.leftHalf.normalizedRect.resolved(in: work, gap: gap)
        let right = LayoutID.rightHalf.normalizedRect.resolved(in: work, gap: gap)
        XCTAssertEqual(left.minX - work.minX, gap)
        XCTAssertEqual(work.maxX - right.maxX, gap)
        XCTAssertEqual(right.minX - left.maxX, gap)
    }

    func testSubsequentExecutionCycling() {
        let snap = makeDualDisplayFixture()
        let gap: CGFloat = 8
        let work = snap.primary!.workArea

        let w1 = makeWindow(id: 1, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        let p1 = SnapPlanner.plan(action: .layout(.leftHalf, allowCycle: true), target: w1, displays: snap, gap: gap)!
        XCTAssertEqual(p1.resolvedLayout, .leftHalf)

        let w2 = makeWindow(id: 1, frame: p1.primaryPlacement!.targetFrame)
        let p2 = SnapPlanner.plan(action: .layout(.leftHalf, allowCycle: true), target: w2, displays: snap, gap: gap)!
        XCTAssertEqual(p2.resolvedLayout, .firstTwoThirds)

        let w3 = makeWindow(id: 1, frame: p2.primaryPlacement!.targetFrame)
        let p3 = SnapPlanner.plan(action: .layout(.leftHalf, allowCycle: true), target: w3, displays: snap, gap: gap)!
        XCTAssertEqual(p3.resolvedLayout, .firstThird)
        XCTAssertEqual(p3.primaryPlacement!.targetFrame, LayoutID.firstThird.normalizedRect.resolved(in: work, gap: gap))
    }

    func testVacantSlotsQuadSeamResizeAndMasterStackReflow() {
        let snap = makeDualDisplayFixture()
        let primary = snap.primary!
        let gap: CGFloat = 8

        let leftRect = LayoutID.leftHalf.normalizedRect.resolved(in: primary.workArea, gap: gap)
        let wLeft = makeWindow(id: 10, frame: leftRect)
        let vacant = SnapPlanner.vacantSlots(on: primary, visibleWindows: [wLeft], gap: gap)
        XCTAssertTrue(vacant.contains(where: { $0.normalized == LayoutID.rightHalf.normalizedRect }))

        let tl = makeWindow(id: 1, frame: LayoutID.topLeftQuarter.normalizedRect.resolved(in: primary.workArea, gap: gap))
        let tr = makeWindow(id: 2, frame: LayoutID.topRightQuarter.normalizedRect.resolved(in: primary.workArea, gap: gap))
        let bl = makeWindow(id: 3, frame: LayoutID.bottomLeftQuarter.normalizedRect.resolved(in: primary.workArea, gap: gap))
        let br = makeWindow(id: 4, frame: LayoutID.bottomRightQuarter.normalizedRect.resolved(in: primary.workArea, gap: gap))
        let quad = [tl, tr, bl, br]

        let seams = SnapPlanner.detectSeams(on: primary, windows: quad, gap: gap)
        let cross = seams.first { if case .intersection = $0.kind { return true }; return false }
        XCTAssertNotNil(cross)

        let resized = SnapPlanner.planSeamResize(
            seam: cross!, delta: CGVector(dx: 100, dy: -60),
            windows: quad, displays: snap, gap: gap
        )
        XCTAssertEqual(resized?.placements.count, 4)

        // 3 survivors after closing one quad window -> master + 2-stack layout!
        let reflow = SnapPlanner.planReflow(remaining: [tl, tr, br], display: primary, gap: gap, generation: 2)
        XCTAssertEqual(reflow?.placements.count, 3)
        XCTAssertEqual(reflow!.placements[0].targetFrame, LayoutID.leftHalf.normalizedRect.resolved(in: primary.workArea, gap: gap))
        XCTAssertEqual(reflow!.placements[1].targetFrame, LayoutID.topRightQuarter.normalizedRect.resolved(in: primary.workArea, gap: gap))
        XCTAssertEqual(reflow!.placements[2].targetFrame, LayoutID.bottomRightQuarter.normalizedRect.resolved(in: primary.workArea, gap: gap))
    }

    // MARK: - 3. WindowHistory & Verified Maximize 1s Esc-Undo Bounds

    func testWindowHistoryAndMaximizeUndoLowerUpperBounds() {
        var hist = WindowHistory()
        let wid = WindowID(cgWindowID: 42, pid: 10)
        let orig = CGRect(x: 100, y: 100, width: 700, height: 500)
        let full = CGRect(x: 8, y: 33, width: 1904, height: 969)

        hist.recordVerifiedSnap(windowID: wid, previousFrame: orig, appliedFrame: full, isMaximize: true, now: 11.0)
        let undoID = hist.maximizeUndo!.id

        // Keypress timestamp BEFORE maximize commit must be rejected!
        XCTAssertNil(hist.consumeMaximizeUndo(now: 10.95, undoID: undoID))
        // Wrong undo ID must be rejected!
        XCTAssertNil(hist.consumeMaximizeUndo(now: 11.2, undoID: undoID + 99))
        // Valid timestamp inside [11.0, 12.0] with matching ID succeeds!
        let undo = hist.consumeMaximizeUndo(now: 11.6, undoID: undoID)
        XCTAssertEqual(undo?.0, wid)
        XCTAssertEqual(undo?.1, orig)
        XCTAssertNil(hist.consumeMaximizeUndo(now: 11.7, undoID: undoID))

        hist.recordVerifiedSnap(windowID: wid, previousFrame: orig, appliedFrame: full, isMaximize: true, now: 13.0)
        XCTAssertNil(hist.consumeMaximizeUndo(now: 14.01))
        XCTAssertNil(hist.maximizeUndo)
    }

    // MARK: - 4. TrackFlow FSM & Phase-Less Wheel Auto-Release

    func testTrackFlowDirectionalTiersPinchStepBackAndDwell() {
        var fsm = TrackFlowFSM()
        _ = fsm.beginSession(now: 1.0, hasVacantSlots: true, phaseLessWheel: false)
        let e1 = fsm.handleScroll(dx: -50, dy: 0, now: 1.05)
        XCTAssertEqual(e1, [.updateHUD(tier: 1, selection: .layout(.leftHalf), haptic: true)])
        let e2 = fsm.handleScroll(dx: -80, dy: 0, now: 1.10)
        XCTAssertEqual(e2, [.updateHUD(tier: 2, selection: .layout(.firstTwoThirds), haptic: true)])

        var pinchFSM = TrackFlowFSM()
        _ = pinchFSM.beginSession(now: 2.0, hasVacantSlots: false, phaseLessWheel: false)
        _ = pinchFSM.handleMagnify(delta: -0.22, now: 2.05)
        _ = pinchFSM.handleMagnify(delta: -0.25, now: 2.10)
        let p3 = pinchFSM.handleMagnify(delta: +0.20, now: 2.15)
        XCTAssertEqual(p3, [.updateHUD(tier: 1, selection: .closeWindowStage, haptic: true)])
        XCTAssertEqual(pinchFSM.endSession(), [.hideHUD, .commit(.closeWindowStage)])

        let dwell = fsm.tick(now: 2.65)
        XCTAssertEqual(dwell, [.hideHUD, .commit(.layout(.firstTwoThirds))])
    }

    func testPhaseLessWheelReleasesTapOwnershipAfterIdle() {
        let ring = SPSCRingBuffer<TapIntent>(capacity: 64)
        let motion = TripleBuffer<CoalescedMotion>(initial: CoalescedMotion())
        var output = TapOutput(ring: ring, motionBox: motion)
        var state = TapState()
        let policy = TapPolicy(
            generation: 1, isReady: true, trackFlowEnabled: true,
            trackFlowTitlebarRect: CGRect(x: 100, y: 50, width: 600, height: 36)
        )

        // Start phase-less scroll on titlebar -> consumed
        let d1 = EventRouter.route(
            sample: InputSample(timestamp: 10.0, kind: .scrollWheel, location: CGPoint(x: 300, y: 65), deltaX: -20, scrollPhase: .none, isContinuousScroll: false),
            policy: policy, state: &state, output: &output
        )
        XCTAssertEqual(d1, .consume)
        XCTAssertTrue(state.isTrackFlowActive)

        // After idle (>0.28s), scrolling off titlebar MUST emit .trackFlowEnd and pass through!
        let d2 = EventRouter.route(
            sample: InputSample(timestamp: 10.40, kind: .scrollWheel, location: CGPoint(x: 300, y: 400), deltaY: -30, scrollPhase: .none, isContinuousScroll: false),
            policy: policy, state: &state, output: &output
        )
        XCTAssertEqual(d2, .pass)
        XCTAssertFalse(state.isTrackFlowActive)
        var intents: [TapIntent] = []
        ring.drain { intents.append($0) }
        XCTAssertTrue(intents.contains(where: { if case .trackFlowEnd = $0 { return true }; return false }))

        // Sub-threshold phase-less wheel detent (selection == .none) MUST also close HUD on idle tick!
        var idleFSM = TrackFlowFSM()
        _ = idleFSM.beginSession(now: 1.0, hasVacantSlots: false, phaseLessWheel: true)
        _ = idleFSM.handleScroll(dx: -5, dy: 0, now: 1.01) // below 24pt activation threshold
        let idleEffects = idleFSM.tick(now: 1.35)
        XCTAssertEqual(idleEffects, [.hideHUD])
        XCTAssertEqual(idleFSM.phase, .cancelled)
    }

    // MARK: - 5. AeroShake, DragClassifier & DockLock Automatic Primary

    func testAeroShakeAndDockLockAutomaticPrimary() {
        let orig = CGRect(x: 200, y: 200, width: 800, height: 600)
        XCTAssertEqual(DragClassifier.classify(initialFrame: orig, currentFrame: orig, pointerDelta: CGVector(dx: 40, dy: 0)), .nonWindow)
        XCTAssertEqual(DragClassifier.classify(initialFrame: orig, currentFrame: CGRect(x: 200, y: 200, width: 840, height: 600), pointerDelta: CGVector(dx: 40, dy: 0)), .windowResize)
        XCTAssertEqual(DragClassifier.classify(initialFrame: orig, currentFrame: CGRect(x: 210, y: 200, width: 800, height: 600), pointerDelta: CGVector(dx: 10, dy: 0)), .windowMove)

        let snap = makeDualDisplayFixture()
        // Automatic (`nil`) must resolve to primary display (id 1), so right display (id 3) gets a reveal guard!
        let autoGuards = DockLockPolicy.buildGuards(
            snapshot: snap, lockedDisplayUUID: nil,
            enabled: true, prerequisitesMet: true, suspendedForFullscreen: false
        )
        XCTAssertTrue(autoGuards.contains { $0.displayID == 3 })
        XCTAssertFalse(autoGuards.contains { $0.displayID == 1 })
    }

    func testAeroShakeRequiresRecentReversalsAndHonorsCooldown() {
        var detector = AeroShakeDetector(requiredReversals: 2, minSwingDistance: 30, maxWindowSeconds: 0.5, cooldownSeconds: 1.0)
        XCTAssertFalse(detector.record(x: 0, timestamp: 1.0))
        XCTAssertFalse(detector.record(x: 10, timestamp: 1.05))
        XCTAssertFalse(detector.record(x: 40, timestamp: 1.1))
        XCTAssertFalse(detector.record(x: 0, timestamp: 1.2))
        XCTAssertFalse(detector.record(x: 40, timestamp: 1.8))
        XCTAssertTrue(detector.record(x: 0, timestamp: 1.9))

        XCTAssertFalse(detector.record(x: 40, timestamp: 2.0))
        XCTAssertFalse(detector.record(x: 0, timestamp: 2.1))
        XCTAssertFalse(detector.record(x: 40, timestamp: 3.0))
        XCTAssertTrue(detector.record(x: 0, timestamp: 3.1))
    }

    func testDockLockClampsDownwardMotionUntilPointerRetreats() {
        let guards = DockLockPolicy.buildGuards(
            snapshot: makeDualDisplayFixture(), lockedDisplayUUID: nil,
            enabled: true, prerequisitesMet: true, suspendedForFullscreen: false
        )
        var isClamping = false
        let bottomApproach = CGPoint(x: 2300, y: 1438)
        let blocked = DockLockPolicy.evaluate(
            previous: CGPoint(x: 2290, y: 1430), proposed: bottomApproach,
            guards: guards, isClamping: &isClamping
        )
        XCTAssertEqual(blocked, CGPoint(x: 2300, y: 1432))
        XCTAssertTrue(isClamping)

        XCTAssertNil(DockLockPolicy.evaluate(
            previous: blocked, proposed: CGPoint(x: 2300, y: 1428),
            guards: guards, isClamping: &isClamping
        ))
        XCTAssertTrue(isClamping)

        XCTAssertNil(DockLockPolicy.evaluate(
            previous: blocked, proposed: CGPoint(x: 2300, y: 1416),
            guards: guards, isClamping: &isClamping
        ))
        XCTAssertFalse(isClamping)
    }

    // MARK: - Dock click toggle

    private func dockDecision(
        _ states: [WindowState], frontmostPID: pid_t = 100, regular: Bool = true,
        hidden: Bool = false, record: DockClickToggle.Record = DockClickToggle.Record()
    ) -> DockClickToggle.Decision {
        let windows = states.enumerated().map { index, state in
            makeWindow(id: UInt32(index + 1), frame: CGRect(x: 50, y: 50, width: 600, height: 400), state: state)
        }
        let frontmost = DockClickToggle.FrontmostApp(
            pid: frontmostPID, bundleID: "com.test.app\(frontmostPID)", isRegular: regular, isHidden: hidden && frontmostPID == 100
        )
        return DockClickToggle.decide(
            isClick: true, clickedPID: 100, clickedBundleID: "com.test.app100", frontmost: frontmost,
            wasHidden: hidden, windows: windows, record: record
        )
    }

    func testDockClickMinimizesAllVisibleStandardWindowsAndAllowsHideFallback() {
        let first = WindowID(cgWindowID: 1, pid: 100)
        let second = WindowID(cgWindowID: 2, pid: 100)
        XCTAssertEqual(dockDecision([WindowState()]), .minimize(windowIDs: [first], fallbackToHide: true))
        XCTAssertEqual(dockDecision([
            WindowState(), WindowState(), WindowState(isMinimized: true),
            WindowState(isFullscreen: true), WindowState(isVisible: false)
        ]), .minimize(windowIDs: [first, second], fallbackToHide: true))
    }

    func testDockClickRestoresMinimizedWindowsInForegroundOrBackground() {
        let first = WindowID(cgWindowID: 1, pid: 100)
        let second = WindowID(cgWindowID: 2, pid: 100)
        let minimized = WindowState(isMinimized: true, isVisible: false)
        XCTAssertEqual(dockDecision([minimized, minimized]), .restore(windowIDs: [first, second], unhide: false))
        XCTAssertEqual(dockDecision([minimized], frontmostPID: 200), .restore(windowIDs: [first], unhide: false))
        XCTAssertEqual(dockDecision([minimized], frontmostPID: 200, hidden: true), .restore(windowIDs: [first], unhide: true))
        XCTAssertEqual(dockDecision([WindowState()], frontmostPID: 200, hidden: true), .restore(windowIDs: [], unhide: true))
        XCTAssertEqual(dockDecision([WindowState()], hidden: true), .restore(windowIDs: [], unhide: true))
        XCTAssertEqual(dockDecision([], record: .init(hiddenByDockClick: true)), .restore(windowIDs: [], unhide: true))
    }

    func testDockClickRestoresRecordedWindowsAndLeavesManuallyMinimizedWindowsAlone() {
        let first = WindowID(cgWindowID: 1, pid: 100)
        let minimized = WindowState(isMinimized: true, isVisible: false)
        let record = DockClickToggle.Record(minimizedByDockClick: [first])
        XCTAssertEqual(dockDecision([minimized, minimized], frontmostPID: 200, record: record),
                       .restore(windowIDs: [first], unhide: false))
        XCTAssertEqual(dockDecision([minimized, WindowState()], record: record),
                       .restore(windowIDs: [first], unhide: false))
        XCTAssertEqual(dockDecision([], record: record), .restore(windowIDs: [first], unhide: false))
        XCTAssertEqual(dockDecision([WindowState()], record: record), .minimize(windowIDs: [first], fallbackToHide: true))
    }

    func testDockClickPassesThroughToVisibleBackgroundAppsAndNativeFullscreenApps() {
        let second = WindowID(cgWindowID: 2, pid: 100)
        let record = DockClickToggle.Record(minimizedByDockClick: [second])
        XCTAssertEqual(dockDecision([WindowState(), WindowState(isMinimized: true)], frontmostPID: 200, record: record), .passThrough)
        XCTAssertEqual(dockDecision([WindowState(isFullscreen: true)], record: record), .passThrough)
        XCTAssertEqual(dockDecision([WindowState()], regular: false), .passThrough)
        XCTAssertEqual(dockDecision([]), .passThrough)
    }

    func testDockClickIgnoresNonClicksNonRunningTilesAndMismatchedBundleID() {
        let frontmost = DockClickToggle.FrontmostApp(pid: 100, bundleID: "com.test.app100", isRegular: true, isHidden: false)
        let windows = [makeWindow(id: 1, frame: CGRect(x: 50, y: 50, width: 600, height: 400))]
        XCTAssertEqual(DockClickToggle.decide(isClick: false, clickedPID: 100, clickedBundleID: "com.test.app100",
                                              frontmost: frontmost, wasHidden: false, windows: windows), .ignore)
        XCTAssertEqual(DockClickToggle.decide(isClick: true, clickedPID: nil, clickedBundleID: "com.test.app100",
                                              frontmost: frontmost, wasHidden: false, windows: []), .ignore)
        XCTAssertEqual(DockClickToggle.decide(isClick: true, clickedPID: 100, clickedBundleID: "com.test.other",
                                              frontmost: frontmost, wasHidden: false, windows: windows), .ignore)
    }

    func testDockClickGestureEnforcesDistanceTimeModifiersAndHitZones() {
        let zones = [CGRect(x: 0, y: 0, width: 200, height: 40)]
        let point = CGPoint(x: 30, y: 30)
        let preview = CGRect(x: 20, y: 20, width: 20, height: 20)
        let press = DockClickToggle.LeftPress(location: point, timestamp: 10)
        func isClick(
            _ press: DockClickToggle.LeftPress, releasedAt location: CGPoint = CGPoint(x: 30, y: 30),
            timestamp: TimeInterval = 10.1, previewAtDown: CGRect? = nil, previewAtUp: CGRect? = nil
        ) -> Bool {
            press.isClick(releasedAt: location, timestamp: timestamp, dockZones: zones,
                          previewFrameAtDown: previewAtDown, previewFrameAtUp: previewAtUp)
        }
        XCTAssertTrue(isClick(press, releasedAt: CGPoint(x: 44, y: 30), timestamp: 10.65))
        XCTAssertFalse(isClick(press, releasedAt: CGPoint(x: 44.01, y: 30)))
        XCTAssertFalse(isClick(press, timestamp: 10.651))
        XCTAssertFalse(isClick(press, timestamp: 9.99))
        XCTAssertFalse(isClick(press, releasedAt: CGPoint(x: 30, y: 41)))
        XCTAssertFalse(isClick(.init(location: CGPoint(x: 30, y: 41), timestamp: 10)))
        XCTAssertFalse(isClick(press, previewAtDown: preview))
        XCTAssertFalse(isClick(press, previewAtUp: preview))
        for modifier in [InputModifiers.command, .option, .shift, .control] {
            XCTAssertFalse(isClick(.init(location: point, timestamp: 10, modifiers: modifier)))
        }
    }

    func testDockMouseUpCarriesDragAndModifierHistoryAndTapResetClearsIt() {
        let ring = SPSCRingBuffer<TapIntent>(capacity: 64)
        let motion = TripleBuffer<CoalescedMotion>(initial: CoalescedMotion())
        var output = TapOutput(ring: ring, motionBox: motion)
        var state = TapState()
        let zones = [CGRect(x: 0, y: 0, width: 200, height: 40)]
        let policy = TapPolicy(dockHoverBounds: zones)
        let point = CGPoint(x: 30, y: 30)

        for (intermediate, shouldClick) in [
            (InputSample(timestamp: 1.1, kind: .leftMouseDragged, location: CGPoint(x: 60, y: 30)), false),
            (InputSample(timestamp: 1.1, kind: .flagsChanged, modifiers: .option), false),
            (InputSample(timestamp: 1.1, kind: .leftMouseDragged, location: CGPoint(x: 34, y: 30)), true)
        ] {
            let down = InputSample(timestamp: 1, kind: .leftMouseDown, location: point)
            let up = InputSample(timestamp: 1.2, kind: .leftMouseUp, location: point)
            XCTAssertEqual(EventRouter.route(sample: down, policy: policy, state: &state, output: &output), .pass)
            XCTAssertEqual(EventRouter.route(sample: intermediate, policy: policy, state: &state, output: &output), .pass)
            XCTAssertEqual(EventRouter.route(sample: up, policy: policy, state: &state, output: &output), .pass)
            _ = ring.pop()
            guard case .mouseUp(let location, let time, _, let press)? = ring.pop(), let press else {
                return XCTFail("Expected the mouse-up to carry its Dock press")
            }
            XCTAssertEqual(press.isClick(releasedAt: location, timestamp: time, dockZones: zones,
                                         previewFrameAtDown: nil, previewFrameAtUp: nil), shouldClick)
        }

        let down = InputSample(timestamp: 2, kind: .leftMouseDown, location: point)
        let up = InputSample(timestamp: 2.2, kind: .leftMouseUp, location: point)
        _ = EventRouter.route(sample: down, policy: policy, state: &state, output: &output)
        _ = ring.pop()
        state.resetActiveSessions()
        _ = EventRouter.route(sample: up, policy: policy, state: &state, output: &output)
        XCTAssertEqual(ring.pop(), .mouseUp(location: point, timestamp: 2.2, generation: state.sessionGeneration))
    }

    // MARK: - 6. Wait-Free TripleBuffer Concurrent Stress Test (ARC/COW Safety)

    func testRingBufferMaintainsFIFOAcrossCapacityAndWraparound() {
        let ring = SPSCRingBuffer<Int>(capacity: 9)
        XCTAssertEqual(ring.capacity, 16)
        for value in 0..<16 {
            XCTAssertTrue(ring.push(value))
        }
        XCTAssertFalse(ring.push(-1))
        XCTAssertEqual(ring.availableSpace, 0)

        var received: [Int] = []
        let hasMore = ring.drain(limit: 3) { received.append($0) }
        XCTAssertTrue(hasMore)
        XCTAssertEqual(received, [0, 1, 2])
        XCTAssertEqual(ring.availableSpace, 3)
        for value in 16..<19 {
            XCTAssertTrue(ring.push(value))
        }

        let hasRemaining = ring.drain { received.append($0) }
        XCTAssertFalse(hasRemaining)
        XCTAssertEqual(received, Array(0..<19))
        XCTAssertNil(ring.pop())
        XCTAssertEqual(ring.availableSpace, 16)
    }

    func testTripleBufferConcurrentStressWithArrays() {
        let box = TripleBuffer<TapPolicy>(initial: TapPolicy(generation: 0))
        let iterations = 20_000
        let done = expectation(description: "concurrent reader/writer")
        done.expectedFulfillmentCount = 2

        DispatchQueue.global(qos: .userInteractive).async {
            for i in 1...iterations {
                let p = TapPolicy(
                    generation: UInt64(i),
                    dockRevealGuards: [DockRevealGuard(displayID: 1, minX: 0, maxX: CGFloat(i), triggerY: 1070, bottomY: 1080, clampY: 1072)],
                    dockHoverBounds: [CGRect(x: 0, y: 1000, width: 1920, height: 80)]
                )
                box.publish(p)
            }
            done.fulfill()
        }

        DispatchQueue.global(qos: .userInteractive).async {
            var lastGen: UInt64 = 0
            for _ in 0..<iterations {
                let snap = box.readLatest()
                XCTAssertGreaterThanOrEqual(snap.generation, lastGen, "TripleBuffer generation must be monotonic")
                lastGen = snap.generation
                if snap.generation > 0 {
                    XCTAssertEqual(snap.dockRevealGuards.count, 1)
                }
            }
            done.fulfill()
        }

        wait(for: [done], timeout: 5.0)
    }

    // MARK: - 7. Exclusive Split Divider, Shortcut Recorder Passthrough & Cmd-Tab Return/Number Ownership

    func testSplitDividerExclusiveDragAndCmdTabReturn() {
        let ring = SPSCRingBuffer<TapIntent>(capacity: 64)
        let motion = TripleBuffer<CoalescedMotion>(initial: CoalescedMotion())
        var output = TapOutput(ring: ring, motionBox: motion)
        var state = TapState()

        let hotRect = CGRect(x: 950, y: 400, width: 20, height: 80)
        let policy = TapPolicy(generation: 1, isReady: true, splitDividerHotRect: hotRect)

        // Clicking inside splitDividerHotRect must be consumed & emit splitDividerMouseDown (never DragSnap mouseDown!)
        let dDown = EventRouter.route(
            sample: InputSample(timestamp: 1.0, kind: .leftMouseDown, location: CGPoint(x: 960, y: 440)),
            policy: policy, state: &state, output: &output
        )
        XCTAssertEqual(dDown, .consume)
        XCTAssertTrue(state.isSplitDividerDragActive)
        XCTAssertEqual(ring.pop(), .splitDividerMouseDown(location: CGPoint(x: 960, y: 440), timestamp: 1.0, generation: 1))

        // Drag away and return to start within a single drain: tap tracks `didMove == true` authoritatively!
        _ = EventRouter.route(
            sample: InputSample(timestamp: 1.05, kind: .leftMouseDragged, location: CGPoint(x: 1120, y: 440)),
            policy: policy, state: &state, output: &output
        )
        let dUp = EventRouter.route(
            sample: InputSample(timestamp: 1.1, kind: .leftMouseUp, location: CGPoint(x: 960, y: 440)),
            policy: policy, state: &state, output: &output
        )
        XCTAssertEqual(dUp, .consume)
        XCTAssertFalse(state.isSplitDividerDragActive)
        XCTAssertEqual(ring.pop(), .splitDividerMouseUp(location: CGPoint(x: 960, y: 440), didMove: true, timestamp: 1.1, generation: 1))

        // ShortcutRecorder passthrough allows ⌘Tab to reach recorder
        let recPolicy = TapPolicy(generation: 2, isReady: true, isRecordingShortcut: true, commandTabPlusEnabled: true)
        let dRec = EventRouter.route(
            sample: InputSample(timestamp: 2.0, kind: .keyDown, keyCode: EventRouter.kVK_Tab, modifiers: [.command]),
            policy: recPolicy, state: &state, output: &output
        )
        XCTAssertEqual(dRec, .pass)
        XCTAssertFalse(state.isCmdTabActive)

        // Cmd-Tab dedicated navigation epoch: unrelated policy bumps NEVER satisfy a pending app switch!
        let ctPolicyBefore = TapPolicy(generation: 3, isReady: true, commandTabPlusEnabled: true, cmdTabWindowCount: 2, cmdTabWindowCountEpoch: 0)
        _ = EventRouter.route(
            sample: InputSample(timestamp: 3.0, kind: .keyDown, keyCode: EventRouter.kVK_Tab, modifiers: [.command]),
            policy: ctPolicyBefore, state: &state, output: &output
        )
        XCTAssertTrue(state.isCmdTabActive)
        let openEpoch = state.cmdTabNavEpoch

        // Unrelated policy bump (generation 99, but cmdTabWindowCountEpoch still 0 != openEpoch):
        let ctPolicyUnrelatedBump = TapPolicy(generation: 99, isReady: true, commandTabPlusEnabled: true, cmdTabWindowCount: 2, cmdTabWindowCountEpoch: 0)
        let dStaleNum = EventRouter.route(
            sample: InputSample(timestamp: 3.02, kind: .keyDown, keyCode: 0x12, modifiers: [.command]),
            policy: ctPolicyUnrelatedBump, state: &state, output: &output
        )
        XCTAssertEqual(dStaleNum, .consume)
        XCTAssertTrue(state.isCmdTabActive, "Unrelated policy bump must NOT commit number key before app epoch matches")

        // After MainActor publishes fresh window count with matching navEpoch:
        let ctPolicyFresh = TapPolicy(generation: 100, isReady: true, commandTabPlusEnabled: true, cmdTabWindowCount: 2, cmdTabWindowCountEpoch: openEpoch)
        let dInvalidNum = EventRouter.route(
            sample: InputSample(timestamp: 3.05, kind: .keyDown, keyCode: 0x17, modifiers: [.command]),
            policy: ctPolicyFresh, state: &state, output: &output
        )
        XCTAssertEqual(dInvalidNum, .consume)
        XCTAssertTrue(state.isCmdTabActive, "Invalid number key must NOT drop Cmd-Tab tap ownership")
        let dRet = EventRouter.route(
            sample: InputSample(timestamp: 3.1, kind: .keyDown, keyCode: EventRouter.kVK_Return, modifiers: [.command]),
            policy: ctPolicyFresh, state: &state, output: &output
        )
        XCTAssertEqual(dRet, .consume)
        XCTAssertFalse(state.isCmdTabActive)
    }

    // MARK: - Settings and diagnostics

    func testSettingsPersistAndImportUpdatesExclusionsAndShortcuts() throws {
        let suite = "VeloCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.config, VeloConfiguration())

        let binding = ShortcutBinding(keyCode: 0x00, modifiers: [.control, .option])
        var imported = VeloConfiguration()
        imported.excludedBundleIDs = ["com.test.editor"]
        imported.snapMargin = 16
        imported.shortcuts = [ShortcutActionID.leftHalf.rawValue: binding]
        try store.importJSON(JSONEncoder().encode(imported))

        XCTAssertTrue(store.isExcluded(bundleID: "com.test.editor"))
        XCTAssertFalse(store.isExcluded(bundleID: nil))
        XCTAssertEqual(store.conflictingAction(for: binding, excluding: .rightHalf), .leftHalf)
        XCTAssertNil(store.conflictingAction(for: binding, excluding: .leftHalf))
        XCTAssertEqual(try JSONDecoder().decode(VeloConfiguration.self, from: store.exportJSON()), imported)

        XCTAssertThrowsError(try store.importJSON(Data("{".utf8)))
        XCTAssertEqual(store.config, imported)
        let reopened = SettingsStore(defaults: defaults)
        XCTAssertEqual(reopened.config, imported)
        XCTAssertTrue(reopened.isExcluded(bundleID: "com.test.editor"))
    }

    func testTelemetrySummarizesLatencyAndCacheActivity() {
        let telemetry = Telemetry()
        let empty = telemetry.snapshot()
        XCTAssertEqual(empty.totalTapEvents, 0)
        XCTAssertEqual(empty.p99BucketMicros, 0)
        XCTAssertEqual(empty.thumbnailHitRate, 0)

        for _ in 0..<98 {
            telemetry.recordTapCallback(microseconds: 10)
        }
        telemetry.recordTapCallback(microseconds: 25)
        telemetry.recordTapCallback(microseconds: 70)
        telemetry.recordTapDisabled()
        telemetry.recordDroppedIntent()
        telemetry.recordThumbnailHit()
        telemetry.recordThumbnailMiss()
        telemetry.setThumbnailCacheBytes(4096)

        let summary = telemetry.snapshot()
        XCTAssertEqual(summary.totalTapEvents, 100)
        XCTAssertEqual(summary.avgCallbackMicros, 10.75)
        XCTAssertEqual(summary.maxCallbackMicros, 70)
        XCTAssertEqual(summary.p99BucketMicros, 25)
        XCTAssertEqual(summary.tapDisableCount, 1)
        XCTAssertEqual(summary.droppedIntents, 1)
        XCTAssertEqual(summary.thumbnailHits, 1)
        XCTAssertEqual(summary.thumbnailMisses, 1)
        XCTAssertEqual(summary.thumbnailHitRate, 0.5)
        XCTAssertEqual(summary.thumbnailBytesInCache, 4096)
    }

    // MARK: - Full Concrete Hot-Path Benchmark (TripleBuffer read + EventRouter + Telemetry)

    func testFullConcreteCallbackHotPathUnder5Microseconds() {
        benchmarkCallback(safeMode: false)
    }

    func benchmarkCallback(safeMode: Bool) {
        let snap = makeDualDisplayFixture()
        let guards = DockLockPolicy.buildGuards(
            snapshot: snap, lockedDisplayUUID: "UUID-RIGHT",
            enabled: true, prerequisitesMet: true, suspendedForFullscreen: false
        )
        let policyBox = TripleBuffer<TapPolicy>(initial: TapPolicy(
            generation: 1, isReady: true, safeModeEnabled: safeMode,
            dockPreviewEnabled: true, dockLockEnabled: true,
            dockRevealGuards: guards,
            dockHoverBounds: [CGRect(x: 0, y: 1010, width: 1920, height: 70)]
        ))
        let ring = SPSCRingBuffer<TapIntent>(capacity: 256)
        let motionBox = TripleBuffer<CoalescedMotion>(initial: CoalescedMotion())
        let telemetry = Telemetry()
        var state = TapState()

        let iterations = 100_000
        let t0 = DispatchTime.now().uptimeNanoseconds
        for i in 0..<iterations {
            let s0 = DispatchTime.now().uptimeNanoseconds
            let policy = policyBox.readLatest()
            var output = TapOutput(ring: ring, motionBox: motionBox)
            let sample = InputSample(
                timestamp: Double(i) * 0.008,
                kind: .mouseMoved,
                location: CGPoint(x: CGFloat(i % 1920), y: 500)
            )
            _ = EventRouter.route(sample: sample, policy: policy, state: &state, output: &output)
            telemetry.recordTapCallback(microseconds: (DispatchTime.now().uptimeNanoseconds &- s0) / 1000)
        }
        let elapsedNS = DispatchTime.now().uptimeNanoseconds &- t0
        let avgMicros = Double(elapsedNS) / Double(iterations) / 1000.0
        print("[BENCH] safeMode=\(safeMode) Full concrete callback (TripleBuffer+Router+Telemetry) avg = \(String(format: "%.3f", avgMicros)) µs over \(iterations) events")
        XCTAssertLessThan(avgMicros, 5.0)
    }
}

extension VeloCoreTests {
    func testDividerOnlyOwnsLocalGapAndRestoresBothPreDragFrames() throws {
        let snap = makeDualDisplayFixture()
        let display = try XCTUnwrap(snap.primary)
        let windows = [LayoutID.leftHalf, .rightHalf].enumerated().map { index, layout in
            makeWindow(id: UInt32(index + 1), frame: layout.normalizedRect.resolved(in: display.workArea, gap: 8))
        }
        let seam = try XCTUnwrap(SnapPlanner.detectSeams(on: display, windows: windows, gap: 8).first)
        let grip = seam.handleRect(anchor: CGPoint(x: 960, y: 400), windows: windows)
        XCTAssertEqual(grip, CGRect(x: 955, y: 358, width: 10, height: 84))
        XCTAssertFalse(grip.contains(CGPoint(x: 954, y: 400)))
        XCTAssertFalse(grip.contains(CGPoint(x: 965, y: 400)))
        XCTAssertFalse(grip.contains(CGPoint(x: 960, y: 800)))
        let plan = try XCTUnwrap(SnapPlanner.planSeamResize(
            seam: seam, delta: CGVector(dx: 100, dy: 0), windows: windows, displays: snap, gap: 8
        ))
        var history = WindowHistory()
        history.recordVerifiedSnap(windowID: windows[0].id, previousFrame: .zero,
                                   appliedFrame: windows[0].frame!, isMaximize: false, now: 0)
        history.beginDividerResize(plan, windows: windows)
        for placement in plan.placements {
            XCTAssertTrue(placement.recordHistory)
            history.recordVerifiedSnap(windowID: placement.windowID, previousFrame: placement.targetFrame,
                                       appliedFrame: placement.targetFrame, isMaximize: false, now: 1)
        }
        for window in windows {
            XCTAssertEqual(history.popRestoreFrame(for: window.id), window.frame)
        }
    }

    func testIslandFallbackAndCornerPriority() {
        XCTAssertEqual(SnapIslandModel.selection(zone: nil, inTopBand: true), .maximize)
        XCTAssertNil(SnapIslandModel.selection(zone: nil, inTopBand: false))
        XCTAssertEqual(SnapIslandModel.selection(zone: SnapIslandModel().cards.last?.zones.first,
                                                inTopBand: true), .firstThird)
        let bounds = CGRect(x: -1200, y: -800, width: 1200, height: 800)
        let points: [(CGFloat, CGFloat, LayoutID)] = [
            (-1199, -799, .topLeftQuarter), (-1, -799, .topRightQuarter),
            (-1199, -1, .bottomLeftQuarter), (-1, -1, .bottomRightQuarter)
        ]
        let slot = VacantSlot(id: "half", displayID: 2, normalized: LayoutID.leftHalf.normalizedRect,
                              resolvedFrame: bounds, label: "Half")
        for (x, y, layout) in points {
            let action = SnapIslandModel.edgeAction(at: CGPoint(x: x, y: y), bounds: bounds, threshold: 20) { slot }
            XCTAssertEqual(action, .layout(layout, allowCycle: false))
        }
        XCTAssertEqual(SnapIslandModel.edgeAction(at: CGPoint(x: -1199, y: -400), bounds: bounds,
                                                  threshold: 20) { slot }, .fillVacant(slot))
    }

    func testLegacyAndScopedExclusions() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        var legacy = VeloConfiguration()
        legacy.excludedBundleIDs = ["legacy"]
        let data = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("moduleExclusions"))
        try store.importJSON(data)
        for scope in ExclusionScope.allCases {
            XCTAssertTrue(store.isExcluded(bundleID: "legacy", in: scope))
            if scope != .all { store.update { $0[exclusions: scope] = [scope.rawValue] } }
        }
        let reopened = SettingsStore(defaults: defaults)
        for scope in ExclusionScope.allCases where scope != .all {
            for other in ExclusionScope.allCases {
                XCTAssertEqual(reopened.isExcluded(bundleID: scope.rawValue, in: other), scope == other)
            }
        }
    }

    func testOptionGatePassesTabScrollingThrough() {
        var output = TapOutput(ring: SPSCRingBuffer<TapIntent>(capacity: 64),
                               motionBox: TripleBuffer<CoalescedMotion>(initial: CoalescedMotion()))
        var state = TapState()
        let policy = TapPolicy(generation: 1, isReady: true, trackFlowRequiresOption: true,
                               trackFlowTitlebarRect: CGRect(x: 0, y: 0, width: 800, height: 38))
        for held in [false, true] {
            let sample = InputSample(timestamp: 1, kind: .scrollWheel, location: CGPoint(x: 200, y: 20),
                                     deltaX: 15, modifiers: held ? .option : [], scrollPhase: .began)
            XCTAssertEqual(EventRouter.route(sample: sample, policy: policy, state: &state, output: &output),
                           held ? .consume : .pass)
        }
    }

    func testCommonKeyLabels() {
        let codes: [UInt32] = [23, 22, 26, 28, 25, 29, 33, 30, 41, 39, 43, 47, 44, 27, 24, 42, 50, 48, 53, 51, 117]
        XCTAssertEqual(codes.map(ShortcutBinding.keyLabel), Array("567890[];',./-=\\\u{60}⇥⎋⌫⌦").map(String.init))
        XCTAssertFalse(ShortcutBinding.keyLabel(for: 49).hasPrefix("#"))
        let functions: [UInt32] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        XCTAssertEqual(functions.map(ShortcutBinding.keyLabel), (1...12).map { "F\($0)" })
    }

    func testExtendedActionsAndPresets() {
        let ids = ShortcutActionID.extendedGroups.flatMap(\.ids)
        XCTAssertEqual(Set(ids).count, 38)
        for action in ids {
            XCTAssertNotNil(action.snapAction(cycle: true))
            if let layout = LayoutID(rawValue: action.rawValue) {
                XCTAssertEqual(action.snapAction(cycle: true), .layout(layout, allowCycle: false))
            }
        }
        XCTAssertEqual(ShortcutActionID.autoTileMaster.tilePreset, .masterAndStack)
        XCTAssertEqual(ShortcutActionID.moveLeft.snapAction(cycle: false), .moveBy(CGVector(dx: -10, dy: 0)))
        XCTAssertEqual(ShortcutActionID.widen.snapAction(cycle: false), .resizeBy(.right, 10))
    }

    func testNativeTilingAndPreviewPreferences() {
        XCTAssertTrue(NativeTiling.hasConflict(edge: true, top: false))
        XCTAssertTrue(NativeTiling.hasConflict(edge: false, top: true))
        XCTAssertTrue(NativeTiling.hasConflict(edge: nil, top: nil))
        XCTAssertFalse(NativeTiling.hasConflict(edge: false, top: false))
        var config = VeloConfiguration()
        XCTAssertTrue(config.shouldAnimateSnap(requested: true))
        XCTAssertFalse(config.shouldAnimateSnap(requested: false))
        config.animateSnaps = false
        XCTAssertFalse(config.shouldAnimateSnap(requested: true))
    }

    func testIdlePollingAndSecondaryScreenSizing() {
        XCTAssertGreaterThanOrEqual(MissionControlHitTesting.pollInterval(sceneDetected: false), 2)
        XCTAssertLessThanOrEqual(MissionControlHitTesting.pollInterval(sceneDetected: true), 0.25)
        let display = makeDualDisplayFixture().display(withID: 3)
        XCTAssertEqual(ScreenGeometry.switcherWidth(fitting: 3000, display: display), 2512)
        XCTAssertEqual(ScreenGeometry.switcherWidth(fitting: 500, display: display), 500)
    }
}
