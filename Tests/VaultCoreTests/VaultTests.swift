import Foundation
import Testing
@testable import VaultCore

/// A folder of its own for each test, removed afterwards.
final class Scratch {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("vault-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func folder(_ name: String, files: [String: String] = [:]) throws -> URL {
        let folder = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }
}

@Suite struct ConfigTests {
    @Test func aFileFromVersion1KeepsItsVaults() throws {
        let old = #"""
        {"lockedApps":[{"addedAt":804544107.5,"bundleIdentifier":"com.example.app","name":"Example","path":"/Applications/Example.app"}],
         "settings":{"autoRelockMinutes":0,"biometricsEnabled":false,"launchAtLogin":true,"onboarded":true},
         "vaults":[{"id":"0B3C1E9A-6B0F-4F5C-9E36-0C6B1B7B0A11","name":"Taxes","sparsebundlePath":"/a/Taxes.sparsebundle",
                    "originalPath":"/a/Taxes","createdAt":804544107.5,"rememberPassword":false}]}
        """#
        let config = try JSONDecoder().decode(VaultConfig.self, from: Data(old.utf8))
        #expect(config.vaults.map(\.name) == ["Taxes"])
        #expect(config.lockedApps.count == 1)
        #expect(config.settings.onboarded && !config.settings.biometricsEnabled)
        #expect(config.watches.isEmpty)
    }

    @Test func anUnreadableFileIsSetAside() throws {
        let scratch = try Scratch()
        let store = ConfigStore(directory: scratch.url)
        try Data("{ broken".utf8).write(to: store.fileURL)
        guard case .unreadable(let kept?) = store.load() else { Issue.record("expected unreadable"); return }
        #expect(try String(contentsOf: kept, encoding: .utf8) == "{ broken")
    }

    @Test func savesPrivatelyAndReadsBack() throws {
        let scratch = try Scratch()
        let store = ConfigStore(directory: scratch.url.appendingPathComponent("new"))
        var config = VaultConfig()
        var watch = WatchedFolder(name: "Drive", path: "/Volumes/Drive")
        watch.setRule(.writeOnly, for: AppIdentity(key: "team:X:y", name: "Y", path: "/Y.app"))
        config.watches = [watch]
        try store.save(config)
        guard case .ok(let back) = store.load() else { Issue.record("not read"); return }
        #expect(back.watches.first?.rules.first?.permission == .writeOnly)
        let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

@Suite struct FolderRuleTests {
    let home = URL(fileURLWithPath: "/Users/someone")

    @Test(arguments: ["/", "/Users", "/Users/someone", "/Users/someone/Documents", "/Users/someone/Library/Mail",
                      "/System/Library", "/Applications/Example.app", "/Volumes/Drive", "/usr/local"])
    func refuses(_ path: String) { #expect(FolderRules.refusal(toSeal: URL(fileURLWithPath: path), home: home) != nil) }

    @Test(arguments: ["/Users/someone/Documents/Taxes", "/Volumes/Drive/Private", "/Users/someone/Library2"])
    func allows(_ path: String) { #expect(FolderRules.refusal(toSeal: URL(fileURLWithPath: path), home: home) == nil) }

    @Test func namesHoldNoPaths() {
        for bad in ["", "  ", "../up", "a/b", "a:b", ".hidden", "a\nb"] { #expect(FolderRules.cleanName(bad) == nil) }
        #expect(FolderRules.cleanName("  Taxes 2026 ") == "Taxes 2026")
    }

    @Test func insideIsNotASharedPrefix() {
        #expect(FolderRules.isInside("/Volumes/A/x", root: "/Volumes/A"))
        #expect(!FolderRules.isInside("/Volumes/A2/x", root: "/Volumes/A"))
    }
}

/// Real encrypted images, made with hdiutil in a temporary folder.
@Suite(.serialized) struct VaultTests {
    @Test func sealsOpensAndReturnsEverything() throws {
        let scratch = try Scratch()
        let files = ["note.txt": "private words", "deep/er/ünïcode ž.txt": "more", ".hidden": "h"]
        let folder = try scratch.folder("Papers", files: files)
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/link", withDestinationPath: "note.txt")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)

        let sealed = try VaultManager.sealFolder(at: folder, name: "Papers", password: "right pass", rememberPassword: false)
        #expect(sealed.leftover == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(VaultManager.openVaults([sealed.record]).isEmpty)
        #expect(!(try bytes(of: URL(fileURLWithPath: sealed.record.sparsebundlePath), contain: "private words")))
        #expect(throws: VaultError.wrongPassword) { try VaultManager.unlock(sealed.record, password: "wrong") }

        // An edit made while it was open comes back too.
        let mount = try VaultManager.unlock(sealed.record, password: "right pass")
        try Data("edited".utf8).write(to: mount.appendingPathComponent("new.txt"))

        // The bug this guards: an open vault used to take any password.
        #expect(throws: VaultError.wrongPassword) { try VaultManager.unseal(sealed.record, password: "wrong", keepInTrash: false) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let restored = try VaultManager.unseal(sealed.record, password: "right pass", keepInTrash: false)
        #expect(restored.path == folder.path)
        for (path, text) in files {
            #expect(try String(contentsOf: restored.appendingPathComponent(path), encoding: .utf8) == text)
        }
        #expect(try String(contentsOf: restored.appendingPathComponent("new.txt"), encoding: .utf8) == "edited")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: restored.path + "/link") == "note.txt")
        #expect(FileManager.default.fileExists(atPath: restored.path + "/empty"))
        #expect(!FileManager.default.fileExists(atPath: sealed.record.sparsebundlePath))
    }

    @Test func anOpenFileKeepsTheVaultOpenUnlessForced() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("Busy", files: ["a.txt": "a"])
        let record = try VaultManager.sealFolder(at: folder, name: "Busy", password: "p", rememberPassword: false).record
        let mount = try VaultManager.unlock(record, password: "p")
        let handle = try FileHandle(forReadingFrom: mount.appendingPathComponent("a.txt"))
        #expect(throws: VaultError.busy) { try VaultManager.lock(record) }
        #expect(!VaultManager.openVaults([record]).isEmpty)
        try handle.close()
        try VaultManager.lock(record)
        #expect(VaultManager.openVaults([record]).isEmpty)
    }

    @Test func nothingIsRemovedWhenACopyCannotBeMade() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("Locked", files: ["ok.txt": "ok", "no.txt": "no"])
        let unreadable = folder.appendingPathComponent("no.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        #expect(throws: VaultError.self) {
            try VaultManager.sealFolder(at: folder, name: "Locked", password: "p", rememberPassword: false)
        }
        #expect(FileManager.default.fileExists(atPath: folder.path + "/ok.txt"))
        #expect(!FileManager.default.fileExists(atPath: scratch.url.path + "/Locked.sparsebundle"))
    }

    @Test func aRestoreNeverMixesWithAFolderThatIsThere() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("Twice", files: ["mine.txt": "mine"])
        let record = try VaultManager.sealFolder(at: folder, name: "Twice", password: "p", rememberPassword: false).record
        _ = try scratch.folder("Twice", files: ["other.txt": "other"])
        let restored = try VaultManager.unseal(record, password: "p", keepInTrash: false)
        #expect(restored.lastPathComponent == "Twice (Restored)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["other.txt"])
    }

    @Test func theComparisonSeesOneChangedByte() throws {
        let scratch = try Scratch()
        let a = try scratch.folder("a", files: ["x/f.bin": "same size 1"]), b = try scratch.folder("b", files: ["x/f.bin": "same size 2"])
        #expect(throws: VaultError.self) { try Manifest(of: a).verifyCopy(from: a, to: b) }
        #expect(throws: Never.self) { try Manifest(of: a).verifyCopy(from: a, to: a) }
    }

    private func bytes(of folder: URL, contain text: String) throws -> Bool {
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            if let data = try? Data(contentsOf: file), data.range(of: Data(text.utf8)) != nil { return true }
        }
        return false
    }
}
