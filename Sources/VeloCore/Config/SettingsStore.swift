import CoreGraphics
import Foundation

/// Action bound to a global keyboard shortcut (covers all layouts + quick actions + auto-tile).
public enum ShortcutActionID: String, CaseIterable, Sendable, Codable, Identifiable {
    // Core layouts
    case leftHalf, rightHalf, topHalf, bottomHalf, centerHalf
    case maximize, almostMaximize, maximizeHeight, center, restore
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case topLeftQuarter, topRightQuarter, bottomLeftQuarter, bottomRightQuarter
    case nextDisplay, previousDisplay
    // Incremental move / resize
    case makeLarger, makeSmaller
    // Auto-tile (+20%)
    case autoTileTwo, autoTileThree, autoTileQuad
    // Quick actions
    case hideAllWindows, hideOtherWindows, closeWindow, quitApp

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .topHalf: return "上半屏"
        case .bottomHalf: return "下半屏"
        case .centerHalf: return "居中半屏"
        case .maximize: return "最大化"
        case .almostMaximize: return "近似最大化"
        case .maximizeHeight: return "高度最大化"
        case .center: return "窗口居中"
        case .restore: return "还原窗口"
        case .firstThird: return "左三分之一"
        case .centerThird: return "中三分之一"
        case .lastThird: return "右三分之一"
        case .firstTwoThirds: return "左三分之二"
        case .lastTwoThirds: return "右三分之二"
        case .topLeftQuarter: return "左上四分之一"
        case .topRightQuarter: return "右上四分之一"
        case .bottomLeftQuarter: return "左下四分之一"
        case .bottomRightQuarter: return "右下四分之一"
        case .nextDisplay: return "移动到下个显示器"
        case .previousDisplay: return "移动到上个显示器"
        case .makeLarger: return "放大窗口"
        case .makeSmaller: return "缩小窗口"
        case .autoTileTwo: return "智能双列平铺"
        case .autoTileThree: return "智能三列平铺"
        case .autoTileQuad: return "智能四宫格平铺"
        case .hideAllWindows: return "隐藏/恢复所有窗口"
        case .hideOtherWindows: return "隐藏其他窗口"
        case .closeWindow: return "关闭当前窗口"
        case .quitApp: return "退出当前应用"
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
        case 0x31: return "Space"
        case 0x18: return "+"
        case 0x1B: return "-"
        case 0x00: return "A"; case 0x0B: return "B"; case 0x08: return "C"; case 0x02: return "D"
        case 0x0E: return "E"; case 0x03: return "F"; case 0x05: return "G"; case 0x04: return "H"
        case 0x22: return "I"; case 0x26: return "J"; case 0x28: return "K"; case 0x25: return "L"
        case 0x2E: return "M"; case 0x2D: return "N"; case 0x1F: return "O"; case 0x23: return "P"
        case 0x0C: return "Q"; case 0x0F: return "R"; case 0x01: return "S"; case 0x11: return "T"
        case 0x20: return "U"; case 0x09: return "V"; case 0x0D: return "W"; case 0x07: return "X"
        case 0x10: return "Y"; case 0x06: return "Z"
        case 0x12: return "1"; case 0x13: return "2"; case 0x14: return "3"; case 0x15: return "4"
        default:   return "#\(code)"
        }
    }
}

/// Codable snapshot of all Velo preferences (supports 1-click JSON export/import).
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
    public var commandTabPlusEnabled: Bool = true
    public var missionControlProEnabled: Bool = true
    public var respectStageManager: Bool = true
    public var subsequentCycleEnabled: Bool = true
    public var animateSnaps: Bool = true
    public var excludeFullscreen: Bool = true
    public var launchAtLogin: Bool = false
    public var hapticsEnabled: Bool = true
    public var showMenuBarIcon: Bool = true
    public var hasCompletedOnboarding: Bool = false

    public var snapMargin: Double = 8
    public var edgeTriggerThreshold: Double = 20
    public var accentHex: String = "#0A84FF"
    public var excludedBundleIDs: [String] = []
    public var shortcuts: [String: ShortcutBinding] = VeloConfiguration.defaultShortcuts()

    public init() {}

    public static func defaultShortcuts() -> [String: ShortcutBinding] {
        let ctrlOpt: InputModifiers = [.control, .option]
        let ctrlOptShift: InputModifiers = [.control, .option, .shift]
        let optCmd: InputModifiers = [.option, .command]
        let ctrlOptCmd: InputModifiers = [.control, .option, .command]
        return [
            ShortcutActionID.leftHalf.rawValue:          ShortcutBinding(keyCode: 0x7B, modifiers: ctrlOpt),
            ShortcutActionID.rightHalf.rawValue:         ShortcutBinding(keyCode: 0x7C, modifiers: ctrlOpt),
            ShortcutActionID.maximize.rawValue:          ShortcutBinding(keyCode: 0x7E, modifiers: ctrlOpt),
            ShortcutActionID.center.rawValue:            ShortcutBinding(keyCode: 0x7D, modifiers: ctrlOpt),
            ShortcutActionID.restore.rawValue:           ShortcutBinding(keyCode: 0x33, modifiers: ctrlOpt),
            ShortcutActionID.firstThird.rawValue:        ShortcutBinding(keyCode: 0x7B, modifiers: ctrlOptShift),
            ShortcutActionID.centerThird.rawValue:       ShortcutBinding(keyCode: 0x7E, modifiers: ctrlOptShift),
            ShortcutActionID.lastThird.rawValue:         ShortcutBinding(keyCode: 0x7C, modifiers: ctrlOptShift),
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
    private var _exclusionSet: Set<String>

    public var config: VeloConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return _config
    }

    public var excludedBundleIDSet: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return _exclusionSet
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let initial: VeloConfiguration
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(VeloConfiguration.self, from: data) {
            initial = decoded
        } else {
            initial = VeloConfiguration()
        }
        self._config = initial
        self._exclusionSet = Set(initial.excludedBundleIDs)
    }

    public func update(_ mutate: (inout VeloConfiguration) -> Void) {
        lock.lock()
        var next = _config
        mutate(&next)
        let changed = (next != _config)
        if changed {
            _config = next
            _exclusionSet = Set(next.excludedBundleIDs)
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
    public func isExcluded(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        lock.lock()
        defer { lock.unlock() }
        return _exclusionSet.contains(bundleID)
    }

    /// Detect if a proposed shortcut conflicts with an existing binding.
    public func conflictingAction(for binding: ShortcutBinding, excluding action: ShortcutActionID) -> ShortcutActionID? {
        let snap = config
        for (raw, existing) in snap.shortcuts where raw != action.rawValue && existing == binding {
            return ShortcutActionID(rawValue: raw)
        }
        return nil
    }

    public func exportJSON() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(config)
    }

    public func importJSON(_ data: Data) throws {
        let decoded = try JSONDecoder().decode(VeloConfiguration.self, from: data)
        update { $0 = decoded }
    }
}
