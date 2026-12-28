import Foundation

// MARK: - Persisted models

/// An application whose launch is gated behind a password.
public struct LockedApp: Codable, Identifiable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var name: String
    public var path: String
    public var addedAt: Date
    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, name: String, path: String, addedAt: Date = Date()) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.path = path
        self.addedAt = addedAt
    }
}

/// An encrypted folder vault backed by an AES-256 APFS sparsebundle.
public struct VaultRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Absolute path to the `.sparsebundle` that holds the encrypted contents.
    public var sparsebundlePath: String
    /// Where the plain folder lived before it was sealed (for display and restore).
    public var originalPath: String
    public var createdAt: Date
    /// Whether the vault password is kept in the Keychain for Touch ID unlock.
    public var rememberPassword: Bool

    public init(id: UUID = UUID(), name: String, sparsebundlePath: String, originalPath: String,
                createdAt: Date = Date(), rememberPassword: Bool = false) {
        self.id = id
        self.name = name
        self.sparsebundlePath = sparsebundlePath
        self.originalPath = originalPath
        self.createdAt = createdAt
        self.rememberPassword = rememberPassword
    }
}

public struct Settings: Codable, Hashable, Sendable {
    public var biometricsEnabled = true
    public var onboarded = false
    public var launchAtLogin = true

    public init() {}

    // Every key is optional on disk. A key added by a newer version must never
    // make an older file unreadable: that used to empty the whole list of vaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        biometricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .biometricsEnabled) ?? true
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? false
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
    }
}

/// The full on-disk configuration document.
public struct VaultConfig: Codable, Hashable, Sendable {
    public var lockedApps: [LockedApp] = []
    public var vaults: [VaultRecord] = []
    public var watches: [WatchedFolder] = []
    public var settings = Settings()

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lockedApps = try c.decodeIfPresent([LockedApp].self, forKey: .lockedApps) ?? []
        vaults = try c.decodeIfPresent([VaultRecord].self, forKey: .vaults) ?? []
        watches = try c.decodeIfPresent([WatchedFolder].self, forKey: .watches) ?? []
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
    }
}

// MARK: - Persistence

/// Loads and saves `VaultConfig` as JSON. No secrets are stored here: passwords
/// and hashes live in the Keychain (see `SecretStore`).
public struct ConfigStore: Sendable {
    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent("config.json") }

    public init(directory: URL) { self.directory = directory }

    public static let standard = ConfigStore(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Disko Vault", isDirectory: true))

    public enum Loaded: Sendable {
        case ok(VaultConfig)
        /// The file could not be read. It was set aside, never written over.
        case unreadable(keptAt: URL?)
    }

    public func load() -> Loaded {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .ok(VaultConfig()) }
        if let data = try? Data(contentsOf: fileURL),
           let config = try? JSONDecoder().decode(VaultConfig.self, from: data) {
            return .ok(config)
        }
        let kept = directory.appendingPathComponent("config-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.copyItem(at: fileURL, to: kept)
            return .unreadable(keptAt: kept)
        } catch {
            return .unreadable(keptAt: nil)
        }
    }

    public func save(_ config: VaultConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFile.write(try encoder.encode(config), to: fileURL)
    }
}

/// Files only this user can read: they name folders and apps.
enum PrivateFile {
    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
