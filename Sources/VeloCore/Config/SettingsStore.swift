import CoreGraphics
import Foundation

/// Action bound to a global keyboard shortcut (covers all layouts + quick actions + auto-tile).
public enum ShortcutActionID: String, CaseIterable, Sendable, Codable, Identifiable {
    case left70, right30, left30, right70
    case nextWorkspace, toggleSafeMode, groupNextDisplay, groupPreviousDisplay
    case stashLeft, stashRight, stashBottom, peek
    case tileWide, tileLeft70, tileRight70
    // Core layouts
    case leftHalf, rightHalf, topHalf, bottomHalf, centerHalf
    case maximize, almostMaximize, maximizeHeight, center, restore
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case topLeftQuarter, topRightQuarter, bottomLeftQuarter, bottomRightQuarter
    case nextDisplay, previousDisplay
    case firstFourth, secondFourth, thirdFourth, lastFourth, firstThreeFourths, lastThreeFourths
    case topLeftSixth, topCenterSixth, topRightSixth
    case bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case topLeftTwoSixths, topRightTwoSixths, bottomLeftTwoSixths, bottomRightTwoSixths
    case topLeftNinth, topCenterNinth, topRightNinth
    case middleLeftNinth, middleCenterNinth, middleRightNinth
    case bottomLeftNinth, bottomCenterNinth, bottomRightNinth
    case moveLeft, moveRight, moveUp, moveDown, widen, narrow, taller, shorter
    // Incremental move / resize
    case makeLarger, makeSmaller
    // Auto-tile (+20%)
    case autoTileTwo, autoTileThree, autoTileQuad, autoTileMaster
    // Quick actions
    case hideAllWindows, hideOtherWindows, closeWindow, quitApp
    // Multi-display window switching & perspective focus
    case moveWindowDisplayLeft, moveWindowDisplayRight, moveWindowDisplayUp, moveWindowDisplayDown
    case moveScreenWindowsDisplayLeft, moveScreenWindowsDisplayRight, swapDisplayWindows
    case focusDisplayLeft, focusDisplayRight, focusDisplayUp, focusDisplayDown
    case previousWorkspace

    public var id: String { rawValue }

    /// All actions controlled by the multi-display & perspective shortcut master switch.
    public static let displayShortcutActions: [ShortcutActionID] = [
        .moveWindowDisplayLeft, .moveWindowDisplayRight, .moveWindowDisplayUp, .moveWindowDisplayDown,
        .moveScreenWindowsDisplayLeft, .moveScreenWindowsDisplayRight, .swapDisplayWindows,
        .focusDisplayLeft, .focusDisplayRight, .focusDisplayUp, .focusDisplayDown,
        .previousWorkspace, .nextWorkspace,
    ]

    public static let extendedGroups: [(titleKey: String, ids: [ShortcutActionID])] = [
        ("power.wide", [.left70, .right30, .left30, .right70, .centerHalf]),
        ("shortcuts.columns", [.firstFourth, .secondFourth, .thirdFourth, .lastFourth, .firstThreeFourths, .lastThreeFourths]),
        ("shortcuts.sixths", [
            .topLeftSixth, .topCenterSixth, .topRightSixth, .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
            .topLeftTwoSixths, .topRightTwoSixths, .bottomLeftTwoSixths, .bottomRightTwoSixths,
        ]),
        ("shortcuts.ninths", [
            .topLeftNinth, .topCenterNinth, .topRightNinth,
            .middleLeftNinth, .middleCenterNinth, .middleRightNinth,
            .bottomLeftNinth, .bottomCenterNinth, .bottomRightNinth,
        ]),
        ("shortcuts.adjust", [.moveLeft, .moveRight, .moveUp, .moveDown, .widen, .narrow, .taller, .shorter]),
    ]

    public var displayName: String {
        if self != .center, let layout = LayoutID(rawValue: rawValue) { return layout.displayName }
        return L10n.text("shortcut." + rawValue)
    }

    public var tilePreset: AutoTilePreset? {
        switch self {
        case .tileWide: .wide
        case .tileLeft70: .left70
        case .tileRight70: .right70
        case .autoTileTwo: .twoColumns
        case .autoTileThree: .threeColumns
        case .autoTileQuad: .quadGrid
        case .autoTileMaster: .masterAndStack
        default: nil
        }
    }

    public func snapAction(cycle: Bool) -> SnapAction? {
        if let layout = LayoutID(rawValue: rawValue) {
            return .layout(layout, allowCycle: cycle && layout.cycleSequence.count > 1)
        }
        switch self {
        case .restore: return .restore
        case .nextDisplay: return .moveDisplayOffset(1)
        case .previousDisplay: return .moveDisplayOffset(-1)
        case .moveWindowDisplayLeft: return .moveDisplayDirection(.left)
        case .moveWindowDisplayRight: return .moveDisplayDirection(.right)
        case .moveWindowDisplayUp: return .moveDisplayDirection(.up)
        case .moveWindowDisplayDown: return .moveDisplayDirection(.down)
        case .makeLarger: return .scale(delta: 40)
        case .makeSmaller: return .scale(delta: -40)
        case .moveLeft: return .moveBy(CGVector(dx: -10, dy: 0))
        case .moveRight: return .moveBy(CGVector(dx: 10, dy: 0))
        case .moveUp: return .moveBy(CGVector(dx: 0, dy: -10))
        case .moveDown: return .moveBy(CGVector(dx: 0, dy: 10))
        case .widen: return .resizeBy(.right, 10)
        case .narrow: return .resizeBy(.right, -10)
        case .taller: return .resizeBy(.bottom, 10)
        case .shorter: return .resizeBy(.bottom, -10)
        default: return nil
        }
    }
}

/// Serializable hotkey chord (Carbon keyCode + Carbon modifier flags).
public struct ShortcutBinding: Sendable, Codable, Hashable {
    public var keyCode: UInt32
    public var modifiers: InputModifiers

    public init(keyCode: UInt32, modifiers: InputModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayLabel: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option)  { s += "⌥" }
        if modifiers.contains(.shift)   { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        s += Self.keyLabel(for: keyCode)
        return s
    }

    public static func keyLabel(for code: UInt32) -> String {
        switch code {
        case 0x7B: return "←"
        case 0x7C: return "→"
        case 0x7E: return "↑"
        case 0x7D: return "↓"
        case 0x24: return "↩"
        case 0x33: return "⌫"
        case 0x31: return L10n.text("shortcuts.space")
        case 0x18: return "="
        case 0x1B: return "-"
        case 0x00: return "A"; case 0x0B: return "B"; case 0x08: return "C"; case 0x02: return "D"
        case 0x0E: return "E"; case 0x03: return "F"; case 0x05: return "G"; case 0x04: return "H"
        case 0x22: return "I"; case 0x26: return "J"; case 0x28: return "K"; case 0x25: return "L"
        case 0x2E: return "M"; case 0x2D: return "N"; case 0x1F: return "O"; case 0x23: return "P"
        case 0x0C: return "Q"; case 0x0F: return "R"; case 0x01: return "S"; case 0x11: return "T"
        case 0x20: return "U"; case 0x09: return "V"; case 0x0D: return "W"; case 0x07: return "X"
        case 0x10: return "Y"; case 0x06: return "Z"
        case 0x12: return "1"; case 0x13: return "2"; case 0x14: return "3"; case 0x15: return "4"
        case 0x16: return "6"
        case 0x17: return "5"
        case 0x19: return "9"
        case 0x1A: return "7"
        case 0x1C: return "8"
        case 0x1D: return "0"
        case 0x1E: return "]"
        case 0x21: return "["
        case 0x27: return "'"
        case 0x29: return ";"
        case 0x2A: return "\\"
        case 0x2B: return ","
        case 0x2C: return "/"
        case 0x2F: return "."
        case 0x30: return "⇥"
        case 0x32: return "`"
        case 0x35: return "⎋"
        case 0x40: return "F17"
        case 0x41: return "."
        case 0x43: return "×"
        case 0x45: return "+"
        case 0x47: return "Clear"
        case 0x4B: return "÷"
        case 0x4C: return "⌤"
        case 0x4E: return "-"
        case 0x4F: return "F18"
        case 0x50: return "F19"
        case 0x51: return "="
        case 0x52: return "0"
        case 0x53: return "1"
        case 0x54: return "2"
        case 0x55: return "3"
        case 0x56: return "4"
        case 0x57: return "5"
        case 0x58: return "6"
        case 0x59: return "7"
        case 0x5A: return "F20"
        case 0x5B: return "8"
        case 0x5C: return "9"
        case 0x60: return "F5"
        case 0x61: return "F6"
        case 0x62: return "F7"
        case 0x63: return "F3"
        case 0x64: return "F8"
        case 0x65: return "F9"
        case 0x67: return "F11"
        case 0x69: return "F13"
        case 0x6A: return "F16"
        case 0x6B: return "F14"
        case 0x6D: return "F10"
        case 0x6F: return "F12"
        case 0x71: return "F15"
        case 0x73: return "↖"
        case 0x74: return "⇞"
        case 0x75: return "⌦"
        case 0x76: return "F4"
        case 0x77: return "↘"
        case 0x78: return "F2"
        case 0x79: return "⇟"
        case 0x7A: return "F1"
        default:   return "#\(code)"
        }
    }
}

public enum ExclusionScope: String, CaseIterable, Sendable {
    case all, trackFlow, snapping, commandTab, dock
}

/// Codable snapshot of all Velo preferences (supports 1-click JSON export/import).
public struct PowerOptions: Codable, Equatable, Sendable {
    public var ringKey: RingKey?
    public var ring: RingKey {
        get { ringKey ?? .off }
        set { ringKey = newValue }
    }
    public var dragEnabled = false
    public var background = true
    public var move = DragChord.controlOption
    public var resize = DragChord.controlOptionShift
    public var autoRestore = false
    public var island = IslandPreset.standard
    public var flat = false
    public var optionTab = false
    public var bypassVM = true
    public var stash = false
    private var groupsEnabled: Bool?
    public var snapGroups: Bool {
        get { groupsEnabled ?? true }
        set { groupsEnabled = newValue }
    }
}

public struct VeloConfiguration: Sendable, Codable, Equatable {
    public var edgeSnapEnabled: Bool = true
    public var snapIslandEnabled: Bool = true
    public var aeroShakeEnabled: Bool = true
    public var unsnapOnDragEnabled: Bool = true
    public var trackFlowEnabled: Bool = true
    public var splitDividerEnabled: Bool = true
    public var dockPreviewEnabled: Bool = true
    public var flickDockEnabled: Bool = true
    public var dockLockEnabled: Bool = false
    public var dockLockDisplayUUID: String? = nil
    // Optional storage keeps pre-Wave 2 JSON decodable.
    private var autoDetectFlag: Bool?
    private var skipPrivacyFlag: Bool?
    private var privacyIDs: [String]?
    private var privacyKeywords: [String]?
    private var hasMeetingShortcuts: Bool? = true

    public var safeModeAutoDetect: Bool {
        get { autoDetectFlag ?? false }
        set { autoDetectFlag = newValue }
    }
    public var safeModeSkipPrivacyInSwitcher: Bool {
        get { skipPrivacyFlag ?? true }
        set { skipPrivacyFlag = newValue }
    }
    public var safeModePrivacyBundleIDs: [String] {
        get { privacyIDs ?? SafeModePolicy.recommended }
        set { privacyIDs = newValue }
    }
    public var safeModePrivacyTitleKeywords: [String] {
        get { privacyKeywords ?? [] }
        set { privacyKeywords = newValue }
    }

    private var hasDisplayShortcuts: Bool? = true

    fileprivate func migratingShortcuts() -> Self {
        guard hasMeetingShortcuts == nil || hasDisplayShortcuts == nil else { return self }
        var copy = self
        let defaults = Self.defaultShortcuts()
        var additions: [ShortcutActionID] = []
        if hasMeetingShortcuts == nil {
            additions += [.toggleSafeMode, .groupPreviousDisplay, .groupNextDisplay]
            copy.hasMeetingShortcuts = true
        }
        if hasDisplayShortcuts == nil {
            // Only relocate the old factory thirds. Never overwrite a custom chord.
            let thirds: [(ShortcutActionID, ShortcutActionID)] = [
                (.firstThird, .moveWindowDisplayLeft), (.centerThird, .moveWindowDisplayUp),
                (.lastThird, .moveWindowDisplayRight)
            ]
            for (third, move) in thirds where copy.shortcuts[third.rawValue] == defaults[move.rawValue] {
                copy.shortcuts[third.rawValue] = nil
                additions.append(third)
            }
            additions += ShortcutActionID.displayShortcutActions
            copy.hasDisplayShortcuts = true
        }
        for key in additions where !copy.disabledShortcuts.contains(key.rawValue) {
            if let value = defaults[key.rawValue], copy.shortcuts[key.rawValue] == nil,
               !copy.shortcuts.values.contains(value) { copy.shortcuts[key.rawValue] = value }
        }
        return copy
    }

    private var powerOptions: PowerOptions?
    public var power: PowerOptions {
        get { powerOptions ?? PowerOptions() }
        set {
            // Supply new defaults for older configurations only when enabling Stash.
            if newValue.stash && powerOptions?.stash != true {
                let defaults = Self.defaultShortcuts()
                for action in [ShortcutActionID.stashLeft, .stashRight, .stashBottom, .peek] {
                    if shortcuts[action.rawValue] == nil, let binding = defaults[action.rawValue],
                       !shortcuts.values.contains(binding) { shortcuts[action.rawValue] = binding }
                }
            }
            powerOptions = newValue
        }
    }

    public var commandTabPlusEnabled: Bool = true
    public var missionControlProEnabled: Bool = true
    public var respectStageManager: Bool = true
    public var subsequentCycleEnabled: Bool = true
    public var animateSnaps: Bool = true

    public func shouldAnimateSnap(requested: Bool) -> Bool {
        requested && animateSnaps
    }

    public var excludeFullscreen: Bool = true
    public var launchAtLogin: Bool = false
    // Optional backing keeps pre-1.4 JSON fully decodable.
    private var displayShortcutsEnabledFlag: Bool?
    public var displayShortcutsEnabled: Bool {
        get { displayShortcutsEnabledFlag ?? true }
        set { displayShortcutsEnabledFlag = newValue }
    }
    private var warpCursorOnDisplayFocusFlag: Bool?
    public var warpCursorOnDisplayFocus: Bool {
        get { warpCursorOnDisplayFocusFlag ?? true }
        set { warpCursorOnDisplayFocusFlag = newValue }
    }
    private var disabledShortcutsFlag: [String]?
    /// Actions explicitly disabled by the user's per-shortcut switches.
    public var disabledShortcuts: Set<String> {
        get { Set(disabledShortcutsFlag ?? []) }
        set { disabledShortcutsFlag = newValue.isEmpty ? nil : newValue.sorted() }
    }
    public var hapticsEnabled: Bool = true
    public var showMenuBarIcon: Bool = true
    public var hasCompletedOnboarding: Bool = false

    public var snapMargin: Double = 8
    public var edgeTriggerThreshold: Double = 20
    public var accentHex: String = "#0A84FF"
    public var excludedBundleIDs: [String] = []
    // Absent in v1.1 JSON. The original global list remains additive.
    public var moduleExclusions: [String: [String]]?
    public var trackFlowRequiresOption: Bool?

    public subscript(exclusions scope: ExclusionScope) -> [String] {
        get { scope == .all ? excludedBundleIDs : moduleExclusions?[scope.rawValue] ?? [] }
        set {
            if scope == .all {
                excludedBundleIDs = newValue
            } else {
                if moduleExclusions == nil { moduleExclusions = [:] }
                moduleExclusions?[scope.rawValue] = newValue
            }
        }
    }

    public func exclusions(for scope: ExclusionScope) -> Set<String> {
        Set(excludedBundleIDs).union(self[exclusions: scope])
    }

    public func sanitized() -> Self {
        var copy = self
        copy.snapMargin = min(32, max(0, snapMargin))
        copy.edgeTriggerThreshold = min(64, max(8, edgeTriggerThreshold))
        copy.shortcuts = shortcuts.compactMapValues { binding in
            let flags = binding.modifiers.intersection([.command, .control, .option, .shift])
            return flags.isEmpty ? nil : ShortcutBinding(keyCode: binding.keyCode, modifiers: flags)
        }
        return copy
    }

    /// Per-action switch state, independent of the global multi-display master switch.
    public func isShortcutIndividuallyEnabled(_ action: ShortcutActionID) -> Bool {
        if disabledShortcuts.contains(action.rawValue) { return false }
        if [.stashLeft, .stashRight, .stashBottom, .peek].contains(action), !power.stash { return false }
        return true
    }

    /// Effective enablement used by HotKeyCenter and conflict detection.
    public func shortcutEnabled(_ action: ShortcutActionID) -> Bool {
        guard isShortcutIndividuallyEnabled(action) else { return false }
        if ShortcutActionID.displayShortcutActions.contains(action), !displayShortcutsEnabled { return false }
        return true
    }

    public mutating func setShortcutEnabled(_ enabled: Bool, for action: ShortcutActionID) {
        if enabled {
            disabledShortcuts.remove(action.rawValue)
            if shortcuts[action.rawValue] == nil,
               let fallback = Self.defaultShortcuts()[action.rawValue] {
                assignShortcut(fallback, to: action)
            }
        } else {
            disabledShortcuts.insert(action.rawValue)
        }
    }

    public mutating func assignShortcut(_ binding: ShortcutBinding?, to action: ShortcutActionID) {
        if let binding {
            shortcuts = shortcuts.filter { $0.value != binding }
            disabledShortcuts.remove(action.rawValue)
        } else {
            disabledShortcuts.insert(action.rawValue)
        }
        shortcuts[action.rawValue] = binding
    }

    public var shortcuts: [String: ShortcutBinding] = VeloConfiguration.defaultShortcuts()

    public init() {}

    public static func defaultShortcuts() -> [String: ShortcutBinding] {
        let ctrlOpt: InputModifiers = [.control, .option]
        let ctrlOptShift: InputModifiers = [.control, .option, .shift]
        let optCmd: InputModifiers = [.option, .command]
        let ctrlOptCmd: InputModifiers = [.control, .option, .command]
        return [
            ShortcutActionID.toggleSafeMode.rawValue: ShortcutBinding(keyCode: 0x23, modifiers: ctrlOptShift),
            ShortcutActionID.groupNextDisplay.rawValue: ShortcutBinding(keyCode: 0x7C, modifiers: [.control, .option, .command, .shift]),
            ShortcutActionID.groupPreviousDisplay.rawValue: ShortcutBinding(keyCode: 0x7B, modifiers: [.control, .option, .command, .shift]),
            ShortcutActionID.stashLeft.rawValue: ShortcutBinding(keyCode: 0x7B, modifiers: [.control, .command, .shift]),
            ShortcutActionID.stashRight.rawValue: ShortcutBinding(keyCode: 0x7C, modifiers: [.control, .command, .shift]),
            ShortcutActionID.stashBottom.rawValue: ShortcutBinding(keyCode: 0x7D, modifiers: [.control, .command, .shift]),
            ShortcutActionID.peek.rawValue: ShortcutBinding(keyCode: 0x7E, modifiers: [.control, .command, .shift]),
            ShortcutActionID.leftHalf.rawValue:          ShortcutBinding(keyCode: 0x7B, modifiers: ctrlOpt),
            ShortcutActionID.rightHalf.rawValue:         ShortcutBinding(keyCode: 0x7C, modifiers: ctrlOpt),
            ShortcutActionID.maximize.rawValue:          ShortcutBinding(keyCode: 0x7E, modifiers: ctrlOpt),
            ShortcutActionID.center.rawValue:            ShortcutBinding(keyCode: 0x7D, modifiers: ctrlOpt),
            ShortcutActionID.restore.rawValue:           ShortcutBinding(keyCode: 0x33, modifiers: ctrlOpt),
            // Thirds use number keys so ⇧⌃⌥ + arrow directions stay free for cross-display moves.
            ShortcutActionID.firstThird.rawValue:        ShortcutBinding(keyCode: 0x12, modifiers: ctrlOptShift),
            ShortcutActionID.centerThird.rawValue:       ShortcutBinding(keyCode: 0x13, modifiers: ctrlOptShift),
            ShortcutActionID.lastThird.rawValue:         ShortcutBinding(keyCode: 0x14, modifiers: ctrlOptShift),
            ShortcutActionID.topLeftQuarter.rawValue:    ShortcutBinding(keyCode: 0x7B, modifiers: optCmd),
            ShortcutActionID.topRightQuarter.rawValue:   ShortcutBinding(keyCode: 0x7E, modifiers: optCmd),
            ShortcutActionID.bottomLeftQuarter.rawValue: ShortcutBinding(keyCode: 0x7D, modifiers: optCmd),
            ShortcutActionID.bottomRightQuarter.rawValue:ShortcutBinding(keyCode: 0x7C, modifiers: optCmd),
            ShortcutActionID.nextDisplay.rawValue:       ShortcutBinding(keyCode: 0x7C, modifiers: ctrlOptCmd),
            ShortcutActionID.previousDisplay.rawValue:   ShortcutBinding(keyCode: 0x7B, modifiers: ctrlOptCmd),
            ShortcutActionID.makeLarger.rawValue:        ShortcutBinding(keyCode: 0x18, modifiers: ctrlOpt),
            ShortcutActionID.makeSmaller.rawValue:       ShortcutBinding(keyCode: 0x1B, modifiers: ctrlOpt),
            ShortcutActionID.autoTileTwo.rawValue:       ShortcutBinding(keyCode: 0x13, modifiers: ctrlOptCmd),
            ShortcutActionID.autoTileThree.rawValue:     ShortcutBinding(keyCode: 0x14, modifiers: ctrlOptCmd),
            ShortcutActionID.autoTileQuad.rawValue:      ShortcutBinding(keyCode: 0x15, modifiers: ctrlOptCmd),
            ShortcutActionID.hideAllWindows.rawValue:    ShortcutBinding(keyCode: 0x04, modifiers: ctrlOptCmd),
            // Multi-display window moves: ⇧⌃⌥ + arrows
            ShortcutActionID.moveWindowDisplayLeft.rawValue:  ShortcutBinding(keyCode: 0x7B, modifiers: ctrlOptShift),
            ShortcutActionID.moveWindowDisplayRight.rawValue: ShortcutBinding(keyCode: 0x7C, modifiers: ctrlOptShift),
            ShortcutActionID.moveWindowDisplayUp.rawValue:    ShortcutBinding(keyCode: 0x7E, modifiers: ctrlOptShift),
            ShortcutActionID.moveWindowDisplayDown.rawValue:  ShortcutBinding(keyCode: 0x7D, modifiers: ctrlOptShift),
            // Whole-screen batch migration & swap
            ShortcutActionID.moveScreenWindowsDisplayLeft.rawValue:  ShortcutBinding(keyCode: 0x21, modifiers: ctrlOptShift),
            ShortcutActionID.moveScreenWindowsDisplayRight.rawValue: ShortcutBinding(keyCode: 0x1E, modifiers: ctrlOptShift),
            ShortcutActionID.swapDisplayWindows.rawValue:            ShortcutBinding(keyCode: 0x01, modifiers: ctrlOptShift),
            // Perspective focus switching (moves focus/cursor, never windows)
            ShortcutActionID.focusDisplayLeft.rawValue:  ShortcutBinding(keyCode: 0x7B, modifiers: [.option, .command, .shift]),
            ShortcutActionID.focusDisplayRight.rawValue: ShortcutBinding(keyCode: 0x7C, modifiers: [.option, .command, .shift]),
            ShortcutActionID.focusDisplayUp.rawValue:    ShortcutBinding(keyCode: 0x7E, modifiers: [.option, .command, .shift]),
            ShortcutActionID.focusDisplayDown.rawValue:  ShortcutBinding(keyCode: 0x7D, modifiers: [.option, .command, .shift]),
            // Workspace perspective cycling
            ShortcutActionID.previousWorkspace.rawValue: ShortcutBinding(keyCode: 0x21, modifiers: ctrlOptCmd),
            ShortcutActionID.nextWorkspace.rawValue:     ShortcutBinding(keyCode: 0x1E, modifiers: ctrlOptCmd),
        ]
    }
}

/// Fast O(1) thread-safe exclusion checker & persistent configuration store.
public final class SettingsStore: @unchecked Sendable {
    public static let shared = SettingsStore()
    public static let didChangeNotification = Notification.Name("Velo.SettingsStore.didChange")

    private let defaultsKey = "Velo.Configuration.v2"
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var _config: VeloConfiguration
    private var exclusionSets: [ExclusionScope: Set<String>]

    public var config: VeloConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return _config
    }

    public func excludedBundleIDSet(for scope: ExclusionScope) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return exclusionSets[scope] ?? []
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let initial: VeloConfiguration
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(VeloConfiguration.self, from: data) {
            initial = decoded.migratingShortcuts()
        } else {
            initial = VeloConfiguration()
        }
        self._config = initial
        self.exclusionSets = Self.index(initial)
    }

    private static func index(_ config: VeloConfiguration) -> [ExclusionScope: Set<String>] {
        Dictionary(uniqueKeysWithValues: ExclusionScope.allCases.map { ($0, config.exclusions(for: $0)) })
    }

    public func update(_ mutate: (inout VeloConfiguration) -> Void) {
        lock.lock()
        var next = _config
        mutate(&next)
        let changed = (next != _config)
        if changed {
            _config = next
            exclusionSets = Self.index(next)
            if let data = try? JSONEncoder().encode(next) {
                defaults.set(data, forKey: defaultsKey)
            }
        }
        lock.unlock()
        if changed {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    @inline(__always)
    public func isExcluded(bundleID: String?, in scope: ExclusionScope = .all) -> Bool {
        guard let bundleID else { return false }
        lock.lock()
        defer { lock.unlock() }
        return exclusionSets[scope]?.contains(bundleID) == true
    }

    /// Detect if a proposed shortcut conflicts with an existing binding.
    public func conflictingAction(for binding: ShortcutBinding, excluding action: ShortcutActionID) -> ShortcutActionID? {
        let snap = config
        return ShortcutActionID.allCases.first {
            $0 != action && snap.shortcutEnabled($0) && snap.shortcuts[$0.rawValue] == binding
        }
    }

    public func exportJSON() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(config)
    }

    public func importJSON(_ data: Data) throws {
        let decoded = try JSONDecoder().decode(VeloConfiguration.self, from: data)
        let imported = decoded.sanitized().migratingShortcuts()
        update { config in
            let completed = config.hasCompletedOnboarding
            config = imported
            config.hasCompletedOnboarding = completed
        }
    }
}

public enum NativeTiling {
    // macOS 15+ can leave default-on preferences unwritten until first changed.
    public static func hasConflict(edge: Bool?, top: Bool?) -> Bool {
        edge != false || top != false
    }
}
