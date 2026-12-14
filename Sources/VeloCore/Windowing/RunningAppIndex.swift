import Foundation

public protocol RunningAppInfo {
    var processIdentifier: pid_t { get }
    var isTerminated: Bool { get }
    var localizedName: String? { get }
}

public enum RunningAppIndex {
    /// Applications without a BSD process can share PID -1. On PID reuse,
    /// prefer a live application and otherwise preserve the first entry.
    public static func byPID<App: RunningAppInfo>(_ apps: [App]) -> [pid_t: App] {
        let entries = apps.compactMap { app -> (pid_t, App)? in
            let pid = app.processIdentifier
            return pid > 0 ? (pid, app) : nil
        }
        return Dictionary(entries, uniquingKeysWith: { first, next in
            first.isTerminated && !next.isTerminated ? next : first
        })
    }

    public static func namesByPID<App: RunningAppInfo>(_ apps: [App]) -> [pid_t: String] {
        byPID(apps).mapValues { $0.localizedName ?? "" }
    }
}
