import Foundation
import CoreServices

/// A file some process holds open.
struct OpenFile: Hashable {
    let process: ProcessRef
    let path: String
    let access: AccessSet
}

/// Reads the kernel's list of open files, for processes this user may look at.
/// About 7 ms for a thousand processes.
struct OpenFileScanner {
    private var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 1024)

    mutating func scan(roots: [String]) -> Set<OpenFile> {
        var found: Set<OpenFile> = []
        let stride = MemoryLayout<proc_fdinfo>.stride
        let mine = getpid()
        for pid in Processes.all() where pid != mine {
            var size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
            if Int(size) >= descriptors.count * stride {
                // It filled the buffer, so there may be more.
                let needed = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / stride
                descriptors = Array(repeating: proc_fdinfo(), count: max(needed, descriptors.count) + 256)
                size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
            }
            guard size > 0 else { continue }
            var process: ProcessRef?
            for descriptor in descriptors.prefix(Int(size) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                guard let (path, access) = Self.file(pid, descriptor.proc_fd),
                      roots.contains(where: { path == $0 || FolderRules.isInside(path, root: $0) }) else { continue }
                if process == nil { process = Processes.reference(pid) ?? ProcessRef(pid: pid, started: 0) }
                found.insert(OpenFile(process: process!, path: path, access: access))
            }
        }
        return found
    }

    private static func file(_ pid: Int32, _ descriptor: Int32) -> (String, AccessSet)? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        var access: AccessSet = []
        if info.pfi.fi_openflags & UInt32(FREAD) != 0 { access.insert(.read) }
        if info.pfi.fi_openflags & UInt32(FWRITE) != 0 { access.insert(.write) }
        // Neither: only waiting to hear about changes, which reads nothing.
        guard !access.isEmpty else { return nil }
        let path = withUnsafeBytes(of: &info.pvip.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return (path, access)
    }
}

/// Reports files that changed under a set of folders. It can't say who did it.
final class ChangeStream {
    private var stream: FSEventStreamRef?
    private let report: ([String]) -> Void

    init?(roots: [String], queue: DispatchQueue, report: @escaping ([String]) -> Void) {
        self.report = report
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagIgnoreSelf
        guard let stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            guard let info else { return }
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            Unmanaged<ChangeStream>.fromOpaque(info).takeUnretainedValue().report(paths)
        }, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, UInt32(flags)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else { stop(); return nil }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }

    /// macOS's own bookkeeping, which changes on its own.
    static func isBookkeeping(_ path: String) -> Bool {
        path.split(separator: "/").contains {
            $0 == ".DS_Store" || $0 == ".localized" || $0.hasPrefix("._") || VaultManager.volumeItems.contains(String($0))
        }
    }
}

/// Looks at the open files under the watched folders several times a second.
///
/// This sees any app of this user that keeps a file open for a moment, and
/// whether it opened it to read or to write. It can miss an app that is done in
/// a blink, even with thousands of small files, and it can't see other users' processes or the system's own.
public final class AccessWatcher: @unchecked Sendable {
    /// Seconds between looks: at rest, and for a while after an app did something
    /// it isn't allowed to. Allowed apps and the system's own don't quicken it:
    /// a drive somebody works from all day would otherwise cost 17% of a core.
    /// Looking oftener was measured: at 0.05 it used 10% of a core and caught
    /// hardly more of the quick ones.
    static let calm = 0.5, busy = 0.1, staysBusyFor = 10.0

    private let queue = DispatchQueue(label: "media.disko.vault.watch", qos: .utility)
    private let report: @Sendable (AccessEvent) -> Void
    private let identifier = AppIdentifier()

    // Used on `queue` only.
    private var roots: [(watch: WatchedFolder, path: String)] = []
    private var scanner = OpenFileScanner()
    private var before: Set<OpenFile> = []
    private var timer: (any DispatchSourceTimer)?
    private var interval = 0.0
    private var lastAlarm = Date.distantPast
    private var lastWriter: [UUID: Date] = [:]
    private var changes: ChangeStream?

    public init(report: @escaping @Sendable (AccessEvent) -> Void) { self.report = report }

    /// The folders to watch with their rules, and where they are now. An empty
    /// list stops everything.
    public func watch(_ folders: [(watch: WatchedFolder, path: String)]) {
        queue.async { [self] in
            let same = folders.map(\.watch.id) == roots.map(\.watch.id) && folders.map(\.path) == roots.map(\.path)
            roots = folders
            guard !same else { return }   // only the rules changed
            before = []
            interval = 0
            changes?.stop()
            changes = nil
            timer?.cancel()
            timer = nil
            guard !roots.isEmpty else { return }
            changes = ChangeStream(roots: roots.map(\.path), queue: queue) { [weak self] in self?.changed($0) }
            schedule(every: Self.calm)
        }
    }

    /// Report again what is open now, for instance because a rule changed.
    public func lookAgain() { queue.async { [self] in before = [] } }

    private func schedule(every seconds: Double) {
        guard seconds != interval else { return }
        interval = seconds
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(Int(seconds * 200)))
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
        self.timer = timer
    }

    private func look() {
        let now = Date()
        let open = scanner.scan(roots: roots.map(\.path))
        let new = Self.new(open, since: before)
        before = open
        for root in roots where open.contains(where: { $0.access.contains(.write) && covers(root.path, $0.path) }) {
            lastWriter[root.watch.id] = now
        }
        if !new.isEmpty, tell(new, now) { lastAlarm = now }
        schedule(every: now.timeIntervalSince(lastAlarm) < Self.staysBusyFor ? Self.busy : Self.calm)
    }

    /// A process that ended during the look has lost its start time. It is still
    /// the one seen before, not another that nobody can name.
    static func new(_ open: Set<OpenFile>, since before: Set<OpenFile>) -> Set<OpenFile> {
        open.subtracting(before).filter { file in
            file.process.started != 0 || !before.contains { $0.process.pid == file.process.pid && $0.path == file.path }
        }
    }

    private struct Visit: Hashable { let watch: UUID; let found: AppIdentifier.Found }

    /// Reports who opened what. True when any of it isn't allowed.
    private func tell(_ files: Set<OpenFile>, _ now: Date) -> Bool {
        var visits: [Visit: (pids: Set<Int32>, access: AccessSet, files: Set<String>)] = [:]
        for file in files {
            // Gone before it could be named: still worth knowing about.
            let found = identifier.identify(file.process) ?? AppIdentifier.Found(app: .unseen, tool: nil)
            for root in roots where covers(root.path, file.path) {
                visits[Visit(watch: root.watch.id, found: found), default: ([], [], [])].pids.insert(file.process.pid)
                visits[Visit(watch: root.watch.id, found: found)]?.access.formUnion(file.access)
                visits[Visit(watch: root.watch.id, found: found)]?.files.insert(file.path)
            }
        }
        var alarm = false
        for (visit, seen) in visits {
            if let watch = roots.first(where: { $0.watch.id == visit.watch })?.watch {
                let verdict = WatchEngine.verdict(watch, app: visit.found.app, tool: visit.found.tool, access: seen.access)
                if verdict != .allowed && verdict != .system { alarm = true }
            }
            report(AccessEvent(watchID: visit.watch, app: visit.found.app, tool: visit.found.tool,
                               pids: seen.pids.sorted(), access: seen.access, files: seen.files.sorted(), date: now))
        }
        return alarm
    }

    /// For tests: whether it is looking at the quick pace.
    var isBusy: Bool { queue.sync { interval == Self.busy } }

    private func changed(_ paths: [String]) {
        let paths = paths.filter { !ChangeStream.isBookkeeping($0) }
        // Changes arrive a little late; an app seen writing explains them.
        func unexplained() -> [(watch: WatchedFolder, files: [String])] {
            roots.compactMap { root in
                let here = Set(paths.filter { covers(root.path, $0) })
                let explained = Date().timeIntervalSince(lastWriter[root.watch.id] ?? .distantPast) <= 4
                return here.isEmpty || explained ? nil : (root.watch, here.sorted())
            }
        }
        guard !unexplained().isEmpty else { return }
        // The news can also come before the next look. An app still writing is
        // then named, instead of being reported as one nobody saw.
        look()
        let now = Date()
        for (watch, files) in unexplained() {
            lastAlarm = now
            schedule(every: Self.busy)
            report(AccessEvent(watchID: watch.id, app: .unseen, access: .write, files: files, date: now))
        }
    }

    private func covers(_ root: String, _ path: String) -> Bool { path == root || FolderRules.isInside(path, root: root) }
}

/// The volumes mounted now, UUID to path.
public enum Volumes {
    public static func mounted() -> [String: String] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey],
                                                         options: [.skipHiddenVolumes]) ?? []
        var found: [String: String] = [:]
        for url in urls {
            if let id = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString {
                found[id] = FolderRules.canonical(url.path)
            }
        }
        return found
    }
}
