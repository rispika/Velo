import Foundation
import XCTest
import VeloCore

final class RunningAppIndexTests: XCTestCase {
    private struct App: RunningAppInfo, Equatable {
        let processIdentifier: pid_t
        let localizedName: String?
        var isTerminated = false
    }

    func testWindowIndexIgnoresInvalidPIDsAndKeepsUniqueApps() {
        let invalid = [-1, -1, 0, -42].map { App(processIdentifier: pid_t($0), localizedName: nil) }
        let first = App(processIdentifier: 11, localizedName: "Editor")
        let second = App(processIdentifier: 12, localizedName: "Browser")
        XCTAssertEqual(RunningAppIndex.byPID(invalid + [first, second]), [11: first, 12: second])
    }

    func testWindowIndexPrefersLiveAppInEitherOrder() {
        let old = App(processIdentifier: 7, localizedName: "Old", isTerminated: true)
        let live = App(processIdentifier: 7, localizedName: "Live")
        XCTAssertEqual(RunningAppIndex.byPID([old, live]), [7: live])
        XCTAssertEqual(RunningAppIndex.byPID([live, old]), [7: live])
    }

    func testCommandTabNamesIgnoreMissingPIDsAndResolveDuplicates() {
        let missing = App(processIdentifier: -1, localizedName: "Missing")
        let names = RunningAppIndex.namesByPID([
            missing, missing, App(processIdentifier: 0, localizedName: nil),
            App(processIdentifier: 1, localizedName: "Old", isTerminated: true),
            App(processIdentifier: 1, localizedName: "Live"),
            App(processIdentifier: 1, localizedName: "Duplicate"),
            App(processIdentifier: 2, localizedName: nil)
        ])
        XCTAssertEqual(names, [1: "Live", 2: ""])
    }
}
