import Foundation
import XCTest
import VeloCore

extension VeloCoreTests {
    func testSafeModeHotPath() {
        XCTAssertFalse(TapPolicy().safeModeEnabled)
        benchmarkCallback(safeMode: true)
    }
}

final class SafeModeTests: XCTestCase {
    func testMatchingAndRedaction() {
        let policy = SafeModePolicy(titleKeywords: ["  salary ", "私聊", "  "])
        XCTAssertTrue(policy.matches("com.tencent.xinWeChat"))
        XCTAssertTrue(policy.matches("editor", title: "My SALARY"))
        XCTAssertTrue(policy.matches("editor", title: "私聊记录"))
        XCTAssertFalse(policy.matches("com.apple.mail.example", title: "work"))
        let title = policy.redactedTitle(appName: "Editor")
        XCTAssertTrue(title.contains("Editor"))
        XCTAssertFalse(title.contains("SALARY"))
        XCTAssertNotEqual(title, "Editor")
        XCTAssertFalse(SafeModePolicy(bundleIDs: []).matches("com.apple.mail"))
    }

    func testDebounceHoldAndOverride() {
        var detector = MeetingDetectorPolicy()
        let zoom: Set<String> = ["us.zoom.xos"]
        XCTAssertFalse(detector.update(running: [], microphone: true, now: 0))
        XCTAssertFalse(detector.update(running: zoom, microphone: true, now: 1))
        XCTAssertFalse(detector.update(running: zoom, microphone: false, now: 2))
        XCTAssertFalse(detector.update(running: zoom, microphone: true, now: 3))
        XCTAssertTrue(detector.update(running: zoom, microphone: true, now: 5))
        XCTAssertFalse(detector.update(running: zoom, microphone: true, now: 6, manual: false))
        XCTAssertTrue(detector.update(running: [], microphone: false, now: 7))
        XCTAssertTrue(detector.update(running: [], microphone: false, now: 19))
        XCTAssertTrue(detector.update(running: zoom, microphone: true, now: 23))
        XCTAssertTrue(detector.update(running: [], microphone: false, now: 25))
        XCTAssertTrue(detector.update(running: [], microphone: false, now: 31))
        XCTAssertFalse(detector.update(running: [], microphone: false, now: 33))
        XCTAssertTrue(detector.update(running: [], microphone: false, now: 35, manual: true))
    }

    func testPresets() {
        for preset in PresentationPreset.allCases {
            let large = CGRect(x: -2600, y: 40, width: 2560, height: 1440)
            let frame = preset.frame(in: large)
            XCTAssertEqual(frame.midX, large.midX)
            XCTAssertEqual(frame.midY, large.midY)
            XCTAssertEqual(frame.width, CGFloat(preset.width))
            let small = CGRect(x: 40, y: -600, width: 1200, height: 540)
            XCTAssertEqual(preset.frame(in: small), CGRect(x: 160, y: -600, width: 960, height: 540))
        }
    }

    func testLegacyConfigurationAndShortcutMigration() throws {
        var old = VeloConfiguration()
        old.power.stash = true
        old.shortcuts.removeValue(forKey: ShortcutActionID.toggleSafeMode.rawValue)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        object["hasMeetingShortcuts"] = nil
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let config = try JSONDecoder().decode(VeloConfiguration.self, from: legacy)
        XCTAssertTrue(config.power.stash)
        XCTAssertFalse(config.safeModeAutoDetect)
        XCTAssertTrue(config.safeModeSkipPrivacyInSwitcher)
        XCTAssertEqual(config.safeModePrivacyBundleIDs, SafeModePolicy.recommended)
        XCTAssertEqual(config.safeModePrivacyTitleKeywords, [])
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        store.update { $0.hasCompletedOnboarding = true }
        try store.importJSON(legacy)
        XCTAssertTrue(store.config.hasCompletedOnboarding)
        let binding = try XCTUnwrap(store.config.shortcuts[ShortcutActionID.toggleSafeMode.rawValue])
        XCTAssertNil(store.conflictingAction(for: binding, excluding: .toggleSafeMode))
        store.update { $0.assignShortcut(nil, to: .toggleSafeMode) }
        try store.importJSON(store.exportJSON())
        XCTAssertNil(store.config.shortcuts[ShortcutActionID.toggleSafeMode.rawValue])
    }
}
