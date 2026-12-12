import Foundation

public struct WorkspaceProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let layouts: [DisplayProfile]
    public let island: IslandPreset
    public let focusApp: String
    public let hideApps: [String]
    public let mode: String

    public static func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    public init(name: String, layouts: [DisplayProfile], island: IslandPreset,
                focusApp: String, hideApps: String, mode: String) {
        self.name = name
        self.layouts = layouts
        self.island = island
        self.focusApp = focusApp.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hideApps = hideApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != focusApp.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.mode = mode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func layout(for displays: DisplaySnapshot) -> DisplayProfile? {
        layouts.first { $0.signature == displays.signature }
    }

    public static func next(after name: String?, in profiles: [Self]) -> Self? {
        guard let index = profiles.firstIndex(where: { $0.name == name }) else { return profiles.first }
        return profiles[(index + 1) % profiles.count]
    }
}

public struct FocusMapping: Sendable {
    private var last: String?
    public init() {}

    /// The optional local Focus store is undocumented. Unknown formats and
    /// permission failures leave the last observed state and manual choice alone.
    public mutating func changed(_ data: Data?, profiles: [WorkspaceProfile]) -> String? {
        guard let data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stores = root["data"] as? [[String: Any]],
              let records = stores.first?["storeAssertionRecords"] as? [[String: Any]] else { return nil }
        if records.isEmpty { last = nil; return nil }
        guard let details = records.last?["assertionDetails"] as? [String: Any],
              let id = details["assertionDetailsModeIdentifier"] as? String,
              !id.isEmpty, id != last else { return nil }
        last = id
        return profiles.first { !$0.mode.isEmpty && $0.mode.lowercased() == id.lowercased() }?.name
            ?? profiles.first { !$0.mode.isEmpty && $0.mode.lowercased() == id.split(separator: ".").last?.lowercased() }?.name
    }
}
