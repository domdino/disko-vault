import Foundation

/// What was done with a file, as the kernel records it on the open file.
public struct AccessSet: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let read = AccessSet(rawValue: 1)
    public static let write = AccessSet(rawValue: 2)

    /// "read", "changed", "read and changed"
    public var verb: String {
        switch self {
        case .read: "read"
        case .write: "changed"
        case [.read, .write]: "read and changed"
        default: "touched"
        }
    }
}

/// What an app may do in a watched folder.
public enum AppPermission: String, Codable, CaseIterable, Hashable, Sendable {
    case readAndWrite, readOnly, writeOnly, nothing

    public var allowed: AccessSet {
        switch self {
        case .readAndWrite: [.read, .write]
        case .readOnly: .read
        case .writeOnly: .write
        case .nothing: []
        }
    }

    public var title: String {
        switch self {
        case .readAndWrite: "Read and write"
        case .readOnly: "Read only"
        case .writeOnly: "Write only"
        case .nothing: "Not allowed"
        }
    }
}

/// Who an app is. `key` comes from its code signature, so another program that
/// only borrows the name does not inherit its permission.
public struct AppIdentity: Codable, Hashable, Sendable {
    public var key: String
    public var name: String
    public var path: String

    public init(key: String, name: String, path: String) {
        self.key = key
        self.name = name
        self.path = path
    }

    /// A visit that was noticed without learning which app it was.
    public static let unseen = AppIdentity(key: "unseen", name: "An app that wasn't seen", path: "")
    public var isUnseen: Bool { key == Self.unseen.key }
    /// Signed by Apple as part of macOS.
    public var isApple: Bool { key.hasPrefix("apple:") }
}

public struct AppRule: Codable, Identifiable, Hashable, Sendable {
    public var app: AppIdentity
    public var permission: AppPermission
    public var addedAt: Date
    public var id: String { app.key }

    public init(app: AppIdentity, permission: AppPermission, addedAt: Date = Date()) {
        self.app = app
        self.permission = permission
        self.addedAt = addedAt
    }
}

/// A folder or drive whose visitors are reported.
public struct WatchedFolder: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var path: String
    /// Finds an external drive again when it is mounted under another name.
    public var volumeUUID: String?
    /// The path below the drive's top folder; empty for the whole drive.
    public var pathOnVolume: String?
    public var enabled: Bool
    /// Freeze an app that isn't allowed, and ask, instead of only reporting it.
    public var pausesApps: Bool
    /// Leave out Finder, Spotlight, previews and Time Machine.
    public var ignoresSystem: Bool
    public var rules: [AppRule]
    public var addedAt: Date

    public init(id: UUID = UUID(), name: String, path: String, volumeUUID: String? = nil, pathOnVolume: String? = nil,
                enabled: Bool = true, pausesApps: Bool = false, ignoresSystem: Bool = true,
                rules: [AppRule] = [], addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.path = path
        self.volumeUUID = volumeUUID
        self.pathOnVolume = pathOnVolume
        self.enabled = enabled
        self.pausesApps = pausesApps
        self.ignoresSystem = ignoresSystem
        self.rules = rules
        self.addedAt = addedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? (path as NSString).lastPathComponent
        volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
        pathOnVolume = try c.decodeIfPresent(String.self, forKey: .pathOnVolume)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        pausesApps = try c.decodeIfPresent(Bool.self, forKey: .pausesApps) ?? false
        ignoresSystem = try c.decodeIfPresent(Bool.self, forKey: .ignoresSystem) ?? true
        rules = try c.decodeIfPresent([AppRule].self, forKey: .rules) ?? []
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    /// A watch for something the user chose.
    public static func forItem(at url: URL) -> WatchedFolder {
        let path = FolderRules.canonical(url.path)
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey, .volumeNameKey])
        let top = values?.volume.map { FolderRules.canonical($0.path) }
        var watch = WatchedFolder(name: (path as NSString).lastPathComponent, path: path)
        if path == "/" { watch.name = values?.volumeName ?? "Macintosh HD" }
        if let top, top.hasPrefix("/Volumes/") {
            watch.volumeUUID = values?.volumeUUIDString
            watch.pathOnVolume = path == top ? "" : String(path.dropFirst(top.count + 1))
        }
        return watch
    }

    /// Where it is now, or nil when its drive isn't connected.
    /// - Parameter volumes: the mounted volumes, UUID to path.
    public func currentPath(volumes: [String: String]) -> String? {
        if let volumeUUID, let pathOnVolume {
            guard let top = volumes[volumeUUID] else { return nil }
            return pathOnVolume.isEmpty ? top : top + "/" + pathOnVolume
        }
        // A drive with no UUID is known by its path alone.
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    public func rule(for app: AppIdentity) -> AppRule? { rules.first { $0.app.key == app.key } }

    public mutating func setRule(_ permission: AppPermission?, for app: AppIdentity) {
        let added = rule(for: app)?.addedAt ?? Date()
        rules.removeAll { $0.app.key == app.key }
        if let permission { rules.append(AppRule(app: app, permission: permission, addedAt: added)) }
    }
}

/// The system's own visitors: they look at every folder there is.
public enum SystemVisitors {
    static let identifiers: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.mds", "com.apple.mds_stores", "com.apple.mdworker",
        "com.apple.mdworker_shared", "com.apple.mdsync", "com.apple.mdbulkimport", "com.apple.backupd", "com.apple.backupd-helper",
        "com.apple.revisiond", "com.apple.fseventsd", "com.apple.filecoordinationd", "com.apple.fskitd",
        "com.apple.DesktopServicesHelper", "com.apple.iconservicesagent", "com.apple.iconservicesd",
        "com.apple.quicklook.QuickLookUIService", "com.apple.quicklook.ThumbnailsAgent", "com.apple.quicklook.satellite",
        "com.apple.quicklookd", "com.apple.appkit.xpc.openAndSavePanelService"
    ]

    /// Only Apple's own signature counts: `key` starts with "apple:" for nothing else.
    public static func contains(_ app: AppIdentity) -> Bool {
        guard app.isApple else { return false }
        let id = String(app.key.dropFirst("apple:".count))
        return identifiers.contains(id) || id.hasPrefix("com.apple.quicklook.") || id.hasPrefix("com.apple.fskit.")
    }
}
