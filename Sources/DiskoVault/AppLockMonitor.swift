import AppKit
import VaultCore

/// Watches for launches of locked apps and gates them behind a password.
///
/// macOS lets no app veto another's launch, so the app starts, is hidden and
/// frozen at once, and goes on only after the password. A deterrent: it stops
/// snoopers, not somebody who quits Disko Vault first.
@MainActor
final class AppLockMonitor {
    /// Never lockable: freezing these takes the session with them.
    static let blocklist: Set<String> = [
        "media.disko.vault", "com.apple.finder", "com.apple.dock", "com.apple.systempreferences",
        "com.apple.loginwindow", "com.apple.controlcenter", "com.apple.systemuiserver",
        "com.apple.notificationcenterui", "com.apple.WindowManager", "com.apple.SecurityAgent"
    ]
    /// An app opened this shortly before Disko Vault was opened by the same login.
    private static let sameLogin: TimeInterval = 120

    /// Asks for the password. What it returns takes the question back.
    var onChallenge: ((NSRunningApplication, @escaping (Bool) -> Void) -> () -> Void)?

    private let pauses: PauseKeeper
    private var locked: Set<String> = []
    /// Per process, not per app: a second copy of a locked app asks again.
    private var granted: Set<pid_t> = []
    private var asking: [pid_t: () -> Void] = [:]
    private var observers: [any NSObjectProtocol] = []

    init(pauses: PauseKeeper) { self.pauses = pauses }

    func setLocked(_ ids: Set<String>) { locked = ids.subtracting(Self.blocklist) }

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ act: @escaping @MainActor (NSRunningApplication) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { if let app { act(app) } }
            })
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.launched($0) }
        observe(NSWorkspace.didTerminateApplicationNotification) { [weak self] in
            self?.ended($0.processIdentifier)
        }
        // At login, a locked app can be up before Disko Vault is.
        for app in NSWorkspace.shared.runningApplications {
            if let since = app.launchDate, Date().timeIntervalSince(since) < Self.sameLogin { launched(app) }
        }
    }

    /// Quit or force quit, perhaps while the question was still up.
    func ended(_ pid: pid_t) {
        granted.remove(pid)
        guard let takeBack = asking.removeValue(forKey: pid) else { return }
        pauses.resume(pid)
        takeBack()
    }

    private func launched(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid > 0, let id = app.bundleIdentifier, locked.contains(id),
              !granted.contains(pid), asking[pid] == nil, let onChallenge else { return }
        asking[pid] = {}
        app.hide()
        pauses.pause(pid)
        let takeBack = onChallenge(app) { [self] allowed in
            asking[pid] = nil
            pauses.resume(pid)
            if allowed {
                granted.insert(pid)
                app.unhide()
                app.activate()
            } else {
                app.terminate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if !app.isTerminated { app.forceTerminate() } }
            }
        }
        if asking[pid] != nil { asking[pid] = takeBack }
    }
}
