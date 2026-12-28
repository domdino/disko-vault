import Foundation
import CryptoKit

public enum VaultError: LocalizedError, Equatable {
    case notADirectory
    case refused(String)
    case badName
    case alreadyVault
    case vaultMissing
    case insufficientSpace(needed: Int64, available: Int64)
    case hdiutilFailed(String)
    case wrongPassword
    case copyFailed(String)
    case changedWhileSealing
    case mountPointNotFound
    case busy

    public var errorDescription: String? {
        switch self {
        case .notADirectory: "That isn't a folder."
        case .refused(let why): why
        case .badName: "Choose another name: no slashes or colons, and it can't start with a period."
        case .alreadyVault: "A vault with that name is already there."
        case .vaultMissing: "The vault isn't where it was. If it's on another drive, connect that drive first."
        case .insufficientSpace(let needed, let available):
            "Not enough free space. This needs \(ByteFormat.string(needed)) and \(ByteFormat.string(available)) is free."
        case .hdiutilFailed(let message): "macOS couldn't work with the vault: \(message)"
        case .wrongPassword: "That password isn't right."
        case .copyFailed(let message): "The files couldn't be copied, so nothing was removed. \(message)"
        case .changedWhileSealing: "Files changed while they were being copied, so nothing was removed. Close the apps using this folder and try again."
        case .mountPointNotFound: "The vault opened, but its volume couldn't be found."
        case .busy: "Files in this vault are still open. Close them, then lock it."
        }
    }
}

public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Creates and opens AES-256 APFS sparsebundles with `hdiutil`.
///
/// The password always goes over stdin, never in the arguments. Nothing is
/// removed until its copy has been compared with it, byte for byte.
public enum VaultManager {
    private static let hdiutil = "/usr/bin/hdiutil"
    private static let headroom: Int64 = 256 * 1024 * 1024

    public struct SealResult: Sendable {
        public let record: VaultRecord
        /// Set when the vault is good but the original folder could not be fully removed.
        public let leftover: URL?
    }

    // MARK: Sealing

    /// Copies a folder into a new encrypted vault beside it, checks the copy,
    /// locks the vault, and only then removes the original.
    public static func sealFolder(at original: URL, name rawName: String, password: String,
                                  rememberPassword: Bool) throws -> SealResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: original.path, isDirectory: &isDir), isDir.boolValue else {
            throw VaultError.notADirectory
        }
        if let why = FolderRules.refusal(toSeal: original) { throw VaultError.refused(why) }
        guard let name = FolderRules.cleanName(rawName) else { throw VaultError.badName }

        let parent = original.deletingLastPathComponent()
        let bundle = parent.appendingPathComponent("\(name).sparsebundle")
        guard !fm.fileExists(atPath: bundle.path) else { throw VaultError.alreadyVault }

        let before = try Manifest(of: original)
        let available = freeSpace(at: parent)
        guard available >= before.bytes + headroom else {
            throw VaultError.insufficientSpace(needed: before.bytes + headroom, available: available)
        }

        do {
            // The image is sparse: this is a ceiling, not space taken. Megabytes,
            // because hdiutil's "b" means 512-byte sectors.
            let megabytes = max(before.bytes * 4 / 1_048_576, 256 * 1024)
            try create(at: bundle, volumeName: name, megabytes: megabytes, password: password)
            let mount = try attach(bundle, password: password)
            do {
                try copyContents(of: original, into: mount)
                try before.verifyCopy(from: original, to: mount)
            } catch {
                try? detach(mount, force: true)
                throw error
            }
            try detach(mount, force: false)
            // Prove it opens again with this password before anything is removed.
            try detach(try attach(bundle, password: password, readOnly: true), force: false)
            guard try Manifest(of: original) == before else { throw VaultError.changedWhileSealing }
        } catch {
            try? fm.removeItem(at: bundle)
            if error is VaultError { throw error }
            throw VaultError.copyFailed(error.localizedDescription)
        }

        try? fm.removeItem(at: original)
        let record = VaultRecord(name: name, sparsebundlePath: bundle.path,
                                 originalPath: original.path, rememberPassword: rememberPassword)
        return SealResult(record: record, leftover: fm.fileExists(atPath: original.path) ? original : nil)
    }

    // MARK: Opening and locking

    /// Opens a vault and returns where it is mounted. One that is already open is
    /// answered as it is: macOS checks no password for an image that is attached.
    public static func unlock(_ record: VaultRecord, password: String) throws -> URL {
        let bundle = try existingBundle(record)
        return try mountPoint(for: bundle) ?? attach(bundle, password: password)
    }

    /// Locks a vault. Throws `.busy` while files in it are open, unless forced.
    public static func lock(_ record: VaultRecord, force: Bool = false) throws {
        guard let mount = mountPoint(for: URL(fileURLWithPath: record.sparsebundlePath)) else { return }
        try detach(mount, force: force)
    }

    /// Copies a vault back to a plain folder, checks the copy, then moves the
    /// encrypted file to the Trash.
    public static func unseal(_ record: VaultRecord, password: String, keepInTrash: Bool = true) throws -> URL {
        let fm = FileManager.default
        let bundle = try existingBundle(record)
        // Lock it first: attaching an open image accepts any password at all.
        try lock(record)
        let mount = try attach(bundle, password: password, readOnly: true)

        let original = URL(fileURLWithPath: record.originalPath)
        let parent = original.deletingLastPathComponent()
        let working = parent.appendingPathComponent(".\(record.name).restoring-\(UUID().uuidString.prefix(8))")
        let destination: URL
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let inside = try Manifest(of: mount)
            let available = freeSpace(at: parent)
            guard available >= inside.bytes + headroom else {
                throw VaultError.insufficientSpace(needed: inside.bytes + headroom, available: available)
            }
            try fm.createDirectory(at: working, withIntermediateDirectories: false)
            try copyContents(of: mount, into: working)
            try inside.verifyCopy(from: mount, to: working)
            destination = freeName(for: original)
            try fm.moveItem(at: working, to: destination)
        } catch {
            try? fm.removeItem(at: working)
            try? detach(mount, force: true)
            if error is VaultError { throw error }
            throw VaultError.copyFailed(error.localizedDescription)
        }
        // Opened read-only, so forcing it closed can lose nothing.
        try detach(mount, force: true)
        if !keepInTrash || (try? fm.trashItem(at: bundle, resultingItemURL: nil)) == nil { try? fm.removeItem(at: bundle) }
        return destination
    }

    /// The vaults that are open now. One `hdiutil` call, however many there are.
    public static func openVaults(_ records: [VaultRecord]) -> [UUID: URL] {
        guard !records.isEmpty else { return [:] }
        let mounts = mountedImages()
        var open: [UUID: URL] = [:]
        for record in records {
            if let mount = mounts[FolderRules.canonical(record.sparsebundlePath)] { open[record.id] = mount }
        }
        return open
    }

    // MARK: hdiutil

    private static func existingBundle(_ record: VaultRecord) throws -> URL {
        guard FileManager.default.fileExists(atPath: record.sparsebundlePath) else { throw VaultError.vaultMissing }
        return URL(fileURLWithPath: record.sparsebundlePath)
    }

    private static func create(at bundle: URL, volumeName: String, megabytes: Int64, password: String) throws {
        let result = try run(["create", "-size", "\(megabytes)m", "-type", "SPARSEBUNDLE", "-fs", "APFS",
                              "-encryption", "AES-256", "-stdinpass", "-volname", volumeName, bundle.path],
                             stdin: password)
        guard result.status == 0 else { throw VaultError.hdiutilFailed(result.message) }
    }

    private static func attach(_ bundle: URL, password: String, readOnly: Bool = false) throws -> URL {
        var arguments = ["attach", bundle.path, "-stdinpass", "-nobrowse", "-plist"]
        if readOnly { arguments.append("-readonly") }
        let result = try run(arguments, stdin: password)
        guard result.status == 0 else {
            throw result.message.localizedCaseInsensitiveContains("authentication")
                ? VaultError.wrongPassword : VaultError.hdiutilFailed(result.message)
        }
        guard let entities = plist(result.output)?["system-entities"] as? [[String: Any]],
              let mount = firstMount(entities) else { throw VaultError.mountPointNotFound }
        return mount
    }

    private static func detach(_ mount: URL, force: Bool) throws {
        // Spotlight and Finder let go within a second or two.
        for attempt in 0..<4 {
            if try run(["detach", mount.path]).status == 0 { return }
            if attempt < 3 { Thread.sleep(forTimeInterval: 0.5) }
        }
        guard force else { throw VaultError.busy }
        let forced = try run(["detach", mount.path, "-force"])
        guard forced.status == 0 else { throw VaultError.hdiutilFailed(forced.message) }
    }

    private static func mountPoint(for bundle: URL) -> URL? {
        mountedImages()[FolderRules.canonical(bundle.path)]
    }

    private static func mountedImages() -> [String: URL] {
        guard let result = try? run(["info", "-plist"]),
              let images = plist(result.output)?["images"] as? [[String: Any]] else { return [:] }
        var found: [String: URL] = [:]
        for image in images {
            guard let path = image["image-path"] as? String,
                  let mount = firstMount(image["system-entities"] as? [[String: Any]] ?? []) else { continue }
            found[FolderRules.canonical(path)] = mount
        }
        return found
    }

    private static func firstMount(_ entities: [[String: Any]]) -> URL? {
        entities.lazy.compactMap { $0["mount-point"] as? String }.first { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0) }
    }

    private static func plist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private struct RunResult { let status: Int32; let output: Data; let message: String }

    private static func run(_ arguments: [String], stdin: String? = nil) throws -> RunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: hdiutil)
        process.arguments = arguments
        // Its errors are read below, so they must be in English on every Mac.
        process.environment = ["LC_ALL": "C", "LANG": "C", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        // Errors go to a file: a warning mixed into the output made its plist unreadable.
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent("disko-vault-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw VaultError.hdiutilFailed("no room for temporary files") }
        defer { try? FileManager.default.removeItem(at: errorURL) }
        let errors = try FileHandle(forWritingTo: errorURL)
        let output = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input
        try process.run()
        if let stdin { try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try? errors.close()
        let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
        return RunResult(status: process.terminationStatus, output: data,
                         message: message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Files

    /// What macOS itself keeps at the top of a volume. Never the user's.
    static let volumeItems: Set<String> = [".Trashes", ".fseventsd", ".TemporaryItems", ".Spotlight-V100",
                                           ".DocumentRevisions-V100", ".vol"]

    private static func copyContents(of source: URL, into destination: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path) where !volumeItems.contains(name) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name),
                                             to: destination.appendingPathComponent(name))
        }
    }

    static func freeName(for wanted: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: wanted.path) else { return wanted }
        let parent = wanted.deletingLastPathComponent(), base = wanted.lastPathComponent
        for n in 1... {
            let next = parent.appendingPathComponent(n == 1 ? "\(base) (Restored)" : "\(base) (Restored \(n))")
            if !fm.fileExists(atPath: next.path) { return next }
        }
        return wanted
    }

    private static func freeSpace(at url: URL) -> Int64 {
        // "Important usage" reads 0 on some external drives, so take the larger.
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
    }
}

/// Everything in a folder: what each thing is, how big, and when it changed.
struct Manifest: Equatable {
    enum Entry: Equatable {
        case folder
        case link(String)
        case file(size: Int64, modified: Date)
    }
    private(set) var entries: [String: Entry] = [:]
    private(set) var bytes: Int64 = 0

    init(of root: URL) throws {
        // Walk by relative path. An error must stop the walk: a folder that
        // could not be read would otherwise be missing from both sides and pass.
        var folders = [""]
        let fm = FileManager.default
        while let folder = folders.popLast() {
            let base = folder.isEmpty ? root.path : root.path + "/" + folder
            for name in try fm.contentsOfDirectory(atPath: base) {
                if folder.isEmpty && VaultManager.volumeItems.contains(name) { continue }
                let relative = folder.isEmpty ? name : folder + "/" + name
                let path = root.path + "/" + relative
                let attributes = try fm.attributesOfItem(atPath: path)
                switch attributes[.type] as? FileAttributeType {
                case .typeDirectory?:
                    entries[relative] = .folder
                    folders.append(relative)
                case .typeSymbolicLink?:
                    entries[relative] = .link(try fm.destinationOfSymbolicLink(atPath: path))
                case .typeRegular?:
                    let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                    entries[relative] = .file(size: size, modified: attributes[.modificationDate] as? Date ?? .distantPast)
                    bytes += size
                default:
                    throw VaultError.copyFailed("“\(name)” is a pipe or a device, which a vault can't hold.")
                }
            }
        }
    }

    /// Compares a copy with what was copied: the same things, and every file the same bytes.
    func verifyCopy(from source: URL, to copy: URL) throws {
        let there = try Manifest(of: copy)
        guard there.entries.count == entries.count else {
            throw VaultError.copyFailed("The copy holds \(there.entries.count) items instead of \(entries.count).")
        }
        for (path, entry) in entries {
            let same: Bool = switch (entry, there.entries[path]) {
            case (.folder, .folder?): true
            case (.link(let a), .link(let b)?): a == b
            case (.file(let a, _), .file(let b, _)?):
                try a == b && Self.digest(source.appendingPathComponent(path)) == Self.digest(copy.appendingPathComponent(path))
            default: false
            }
            guard same else { throw VaultError.copyFailed("“\(path)” didn't copy correctly.") }
        }
    }

    private static func digest(_ url: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
            hash.update(data: chunk)
            return true
        }) {}
        return hash.finalize()
    }
}
