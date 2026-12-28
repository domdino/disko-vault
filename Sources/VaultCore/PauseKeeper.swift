import Foundation

/// Freezes and thaws processes, and remembers which are frozen: an app must
/// never stay stuck because Disko Vault quit or crashed.
public final class PauseKeeper: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var frozen: Set<ProcessRef> = []

    public init(directory: URL) { url = directory.appendingPathComponent("paused.json") }

    /// Thaw whatever an earlier run left frozen. Call once, at launch.
    public func recover() {
        lock.withLock {
            guard let data = try? Data(contentsOf: url),
                  let left = try? JSONDecoder().decode(Set<ProcessRef>.self, from: data) else { return }
            for process in left where Processes.reference(process.pid) == process { kill(process.pid, SIGCONT) }
            try? FileManager.default.removeItem(at: url)
        }
    }

    @discardableResult
    public func pause(_ pid: Int32) -> Bool {
        lock.withLock {
            guard pid > 1, pid != getpid(), let process = Processes.reference(pid) else { return false }
            // Written down first: a crash in between then thaws one that never froze.
            frozen.insert(process)
            save()
            if kill(pid, SIGSTOP) == 0 { return true }
            frozen.remove(process)
            save()
            return false
        }
    }

    public func resume(_ pid: Int32) {
        lock.withLock {
            for process in frozen where process.pid == pid {
                if Processes.reference(pid) == process { kill(pid, SIGCONT) }
                frozen.remove(process)
            }
            save()
        }
    }

    public func resumeAll() {
        lock.withLock {
            for process in frozen where Processes.reference(process.pid) == process { kill(process.pid, SIGCONT) }
            frozen.removeAll()
            save()
        }
    }

    private func save() {
        if frozen.isEmpty { try? FileManager.default.removeItem(at: url) }
        else if let data = try? JSONEncoder().encode(frozen) { try? PrivateFile.write(data, to: url) }
    }

    /// macOS's own apps and services are never frozen: doing it to Finder or a
    /// system service locks up the Mac. Its command-line tools can be.
    public static func mayPause(_ app: AppIdentity, tool: String?) -> Bool {
        if app.isUnseen || app.key.hasSuffix(":media.disko.vault") { return false }
        guard app.isApple else { return true }
        return tool != nil || AppIdentifier.isDeveloperTool(app.path) || ["/bin/", "/usr/bin/", "/sbin/", "/usr/sbin/"].contains { app.path.hasPrefix($0) }
    }
}
