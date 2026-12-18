import Foundation
import XCTest
import VeloCore

final class CrossModuleSynergyTests: XCTestCase {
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

    private var second: DisplayInfo {
        let rect = CGRect(x: 1200, y: -200, width: 1600, height: 900)
        return DisplayInfo(id: 2, uuid: "other", bounds: rect, visibleFrame: rect, workArea: rect, safeFrame: rect)
    }

    private func group() throws -> SnapGroup {
        let members = [window(1, CGRect(x: 8, y: 8, width: 828, height: 784)),
                       window(2, CGRect(x: 844, y: 8, width: 348, height: 784))]
        var graph = SnapGroups()
        graph.reconcile(live: members, placed: Set(members.map(\.id)), displays: displays, gap: 8)
        return try XCTUnwrap(graph.groups.first)
    }

    func testStashRecoveryAndSeam() throws {
        let group = try group()
        let dual = DisplaySnapshot(generation: 4, primaryID: 1, appKitFlipY: 800, displays: [screen(), second])
        let records = group.members.compactMap {
            StashRecord(window: $0, edge: .left, display: screen(), displays: dual, groupID: group.id, protected: true)
        }
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].groupID, records[1].groupID)
        XCTAssertNil(StashRecord(window: group.members[0], edge: .right, display: screen(), displays: dual))
        let data = try JSONEncoder().encode(records)
        XCTAssertEqual(try JSONDecoder().decode([StashRecord].self, from: data), records)
        var old = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first)
        old["groupID"] = nil
        old["safeModeProtected"] = nil
        let record = try JSONDecoder().decode(StashRecord.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(record.groupID)
        XCTAssertNil(record.safeModeProtected)
        XCTAssertEqual(record.original, records.first?.original)
    }

    func testDisplayTransfer() throws {
        let group = try group()
        let plan = try XCTUnwrap(group.planDisplayTransfer(from: screen(), to: second, gap: 8))
        XCTAssertEqual(plan.placements.count, 2)
        let a = plan.placements[0].targetFrame, b = plan.placements[1].targetFrame
        XCTAssertEqual(b.minX - a.maxX, 8)
        XCTAssertEqual((a.maxX + b.minX) / 2, second.workArea.minX + 0.7 * second.workArea.width)
        XCTAssertEqual(a.minY, -192)
        XCTAssertEqual(b.maxX, second.workArea.maxX - 8)
        XCTAssertNil(group.planDisplayTransfer(from: screen(), to: screen(), gap: 8))
    }

    func testDisplayMovesReconcileSplitAndReunitedGroup() throws {
        let dual = DisplaySnapshot(generation: 4, primaryID: 1, appKitFlipY: 800, displays: [screen(), second])
        let members = try group().members
        let ids = Set(members.map(\.id))
        var graph = SnapGroups()
        graph.reconcile(live: members, placed: ids, displays: dual, gap: 8)
        XCTAssertEqual(graph.groups.count, 1)
        let plan = try XCTUnwrap(DisplayNavigation.planMoveScreenWindows(
            members, from: 1, direction: .right, displays: dual))
        let moved = try members.map { member in
            let placement = try XCTUnwrap(plan.placements.first { $0.windowID == member.id })
            return WindowDescriptor(id: member.id, owner: member.owner, cgID: member.cgID,
                                    frame: placement.targetFrame, displayID: 2)
        }
        graph.reconcile(live: [moved[0], members[1]], placed: [moved[0].id], displays: dual, gap: 8)
        XCTAssertTrue(graph.groups.isEmpty)
        graph.reconcile(live: moved, placed: ids, displays: dual, gap: 8)
        XCTAssertEqual(graph.groups.count, 1)
        XCTAssertEqual(graph.groups.first?.screen, second.uuid)
    }

    func testRoundedJunctionTransfer() throws {
        let members = [window(1, CGRect(x: 8, y: 8, width: 587, height: 784)),
                       window(2, CGRect(x: 604, y: 8, width: 588, height: 389)),
                       window(3, CGRect(x: 605, y: 404, width: 587, height: 388))]
        var graph = SnapGroups()
        graph.reconcile(live: members, placed: Set(members.map(\.id)), displays: displays, gap: 8)
        let group = try XCTUnwrap(graph.groups.first)
        let plan = try XCTUnwrap(group.planDisplayTransfer(from: screen(), to: second, gap: 8))
        let frames = plan.placements.map(\.targetFrame)
        XCTAssertEqual(frames[1].minX - frames[0].maxX, 8)
        XCTAssertEqual(frames[1].minX, frames[2].minX)
        XCTAssertEqual(frames[2].minY - frames[1].maxY, 8)
    }

    func testDropZonesAndGrouping() throws {
        let dragged = window(1, area)
        let tiles: [LayoutID] = [.topLeftQuarter, .topHalf, .topRightQuarter, .leftHalf, .maximize,
                                 .rightHalf, .bottomLeftQuarter, .bottomHalf, .bottomRightQuarter]
        for (index, layout) in tiles.enumerated() {
            let point = CGPoint(x: [20, 600, 1180][index % 3], y: [20, 400, 780][index / 3])
            let result = DropSnapPlanner.resolve(window: dragged, point: point, displays: displays, visible: [], gap: 8)
            XCTAssertEqual(result?.plan.resolvedLayout, layout)
            XCTAssertEqual(result?.groupIDs, [])
        }
        let right = window(2, LayoutID.rightHalf.normalizedRect.resolved(in: area, gap: 8))
        let result = try XCTUnwrap(DropSnapPlanner.resolve(window: dragged, point: CGPoint(x: 30, y: 400),
            displays: displays, visible: [dragged, right, window(3, right.frame!)], gap: 8))
        XCTAssertEqual(result.groupIDs, [dragged.id, right.id])
        XCTAssertEqual(result.plan.placements.count, 2)
        XCTAssertNil(DropSnapPlanner.resolve(window: dragged, point: CGPoint(x: -20, y: 0),
                                             displays: displays, visible: [], gap: 0))
    }
}
