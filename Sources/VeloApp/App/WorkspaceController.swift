import Cocoa
import VeloCore

@MainActor
final class WorkspaceController: ObservableObject {
    static let shared = WorkspaceController()
    private let key = "Velo.Workspaces"
    @Published private(set) var profiles: [WorkspaceProfile] = []
    @Published private(set) var active: String?
    private var switching: Task<Void, Never>?
    private var observer: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([WorkspaceProfile].self, from: data) {
            profiles = saved
        }
        monitor()
    }

    func set(_ profile: WorkspaceProfile, remove: Bool = false) {
        guard WorkspaceProfile.valid(profile.name) else { return }
        profiles.removeAll { $0.name == profile.name }
        if !remove { profiles.append(profile) }
        if active == profile.name { active = nil; switching?.cancel() }
        UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: key)
        monitor()
    }

    func next() {
        if let profile = WorkspaceProfile.next(after: active, in: profiles) { activate(profile.name) }
    }

    func activate(_ name: String) {
        guard let profile = profiles.first(where: { $0.name == name }) else { return }
        switching?.cancel()
        active = name
        SettingsStore.shared.update { $0.power.island = profile.island }
        switching = Task {
            let apps = WindowIndex.shared.regularRunningApps()
            let focus = apps.first { $0.bundleIdentifier == profile.focusApp }
            focus?.unhide()
            if let layout = profile.layout(for: DisplayCache.shared.snapshot) {
                await PowerController.shared.restore(layout)
            }
            guard !Task.isCancelled else { return }
            for app in apps where profile.hideApps.contains(app.bundleIdentifier ?? "") { app.hide() }
            focus?.activate(options: [])
        }
    }

    private func monitor() {
        observer?.cancel()
        guard profiles.contains(where: { !$0.mode.isEmpty }) else { return }
        observer = Task {
            var mapping = FocusMapping()
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
            while !Task.isCancelled {
                let data = await Task.detached(priority: .utility) { try? Data(contentsOf: file) }.value
                guard !Task.isCancelled else { return }
                if let name = mapping.changed(data, profiles: profiles) { activate(name) }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}
