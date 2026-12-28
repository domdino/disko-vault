import Foundation

/// One app opening files in one watched folder, as seen in one look.
public struct AccessEvent: Hashable, Sendable {
    public var watchID: UUID
    public var app: AppIdentity
    /// The command-line tool the app used, such as "cp" started from Terminal.
    public var tool: String?
    public var pids: [Int32]
    public var access: AccessSet
    public var files: [String]
    public var date: Date

    public init(watchID: UUID, app: AppIdentity, tool: String? = nil, pids: [Int32] = [],
                access: AccessSet, files: [String], date: Date) {
        self.watchID = watchID
        self.app = app
        self.tool = tool
        self.pids = pids
        self.access = access
        self.files = files
        self.date = date
    }
}

public enum Verdict: String, Codable, Hashable, Sendable {
    case allowed
    /// No rule for this app yet.
    case newApp
    /// The app did something its rule doesn't allow.
    case againstRule
    /// Finder, Spotlight and the like, when the folder leaves them out.
    case system
    /// Something changed and no app was seen doing it.
    case unseen
}

public struct ActivityEntry: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var watchID: UUID
    public var app: AppIdentity
    public var tool: String?
    public var access: AccessSet
    public var verdict: Verdict
    /// The first few files; `fileCount` has the number.
    public var files: [String]
    public var fileCount: Int
    public var first: Date
    public var last: Date
    public var paused = false

    public init(watchID: UUID, app: AppIdentity, tool: String? = nil, access: AccessSet, verdict: Verdict,
                files: [String], fileCount: Int, first: Date, last: Date, paused: Bool = false) {
        self.watchID = watchID
        self.app = app
        self.tool = tool
        self.access = access
        self.verdict = verdict
        self.files = files
        self.fileCount = fileCount
        self.first = first
        self.last = last
        self.paused = paused
    }
}

/// The rules, with no clock and no system calls of their own.
public struct WatchEngine: Sendable {
    public static let keptEntries = 1000
    static let keptFiles = 12
    static let mergeWithin: TimeInterval = 5 * 60
    static let quietFor: TimeInterval = 10 * 60

    public private(set) var activity: [ActivityEntry]
    private var lastNotice: [String: Date] = [:]
    /// Which files each entry has counted, so one opened twice counts once.
    private var counted: [UUID: Set<Int>] = [:]

    public init(activity: [ActivityEntry] = []) { self.activity = activity }

    public struct Outcome: Sendable {
        public let entry: ActivityEntry
        public let notify: Bool
        public let pause: Bool
    }

    public static func verdict(_ watch: WatchedFolder, app: AppIdentity, tool: String? = nil, access: AccessSet) -> Verdict {
        if app.isUnseen { return .unseen }
        // The user's own rule is read first: Finder can be given one too.
        if let rule = watch.rule(for: app) {
            return access.isSubset(of: rule.permission.allowed) ? .allowed : .againstRule
        }
        // A command-line tool that Finder started is not Finder looking around.
        if watch.ignoresSystem && tool == nil && SystemVisitors.contains(app) { return .system }
        return .newApp
    }

    /// Records an event. Nil for what is left out altogether.
    public mutating func handle(_ event: AccessEvent, in watch: WatchedFolder) -> Outcome? {
        guard watch.enabled, !event.access.isEmpty else { return nil }
        let verdict = Self.verdict(watch, app: event.app, tool: event.tool, access: event.access)
        guard verdict != .system else { return nil }

        let entry = record(event, verdict)
        guard verdict == .newApp || verdict == .againstRule else {
            return Outcome(entry: entry, notify: false, pause: false)
        }
        // One notice per app, folder and kind of access every ten minutes. A
        // reader that starts writing is news.
        let key = "\(watch.id)|\(event.app.key)|\(verdict.rawValue)|\(event.access.rawValue)"
        let due = lastNotice[key].map { event.date.timeIntervalSince($0) >= Self.quietFor } ?? true
        if due { lastNotice[key] = event.date }
        return Outcome(entry: entry, notify: due, pause: watch.pausesApps)
    }

    /// Say it again next time, for instance after its rule changed.
    public mutating func forgetNotices(watchID: UUID, app: AppIdentity) {
        lastNotice = lastNotice.filter { !$0.key.hasPrefix("\(watchID)|\(app.key)|") }
    }

    public mutating func markPaused(_ id: UUID) {
        if let i = activity.firstIndex(where: { $0.id == id }) { activity[i].paused = true }
    }

    public mutating func clear(watchID: UUID) { activity.removeAll { $0.watchID == watchID } }

    private mutating func record(_ event: AccessEvent, _ verdict: Verdict) -> ActivityEntry {
        if let i = activity.firstIndex(where: {
            $0.watchID == event.watchID && $0.app.key == event.app.key && $0.tool == event.tool
                && $0.access == event.access && $0.verdict == verdict
                && event.date.timeIntervalSince($0.last) < Self.mergeWithin
        }) {
            var entry = activity.remove(at: i)
            let new = event.files.filter {
                counted[entry.id, default: Set(entry.files.map(\.hashValue))].insert($0.hashValue).inserted
            }
            entry.fileCount += new.count
            entry.files += new.prefix(max(0, Self.keptFiles - entry.files.count))
            entry.last = event.date
            activity.insert(entry, at: 0)
            return entry
        }
        let entry = ActivityEntry(watchID: event.watchID, app: event.app, tool: event.tool, access: event.access,
                                  verdict: verdict, files: Array(event.files.prefix(Self.keptFiles)),
                                  fileCount: event.files.count, first: event.date, last: event.date)
        counted[entry.id] = Set(event.files.map(\.hashValue))
        activity.insert(entry, at: 0)
        // Only an entry still being added to needs its set.
        counted = counted.filter { id, _ in activity.prefix(50).contains { $0.id == id } }
        if activity.count > Self.keptEntries { activity.removeLast(activity.count - Self.keptEntries) }
        return entry
    }
}

/// The list of who came by, kept on this Mac and readable only by this user.
public struct ActivityStore: Sendable {
    public let url: URL
    public init(directory: URL) { url = directory.appendingPathComponent("activity.json") }

    public func load() -> [ActivityEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ActivityEntry].self, from: data)) ?? []
    }

    public func save(_ entries: [ActivityEntry]) throws {
        try PrivateFile.write(try JSONEncoder().encode(entries), to: url)
    }
}
