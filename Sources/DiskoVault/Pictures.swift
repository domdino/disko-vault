#if DEBUG
import SwiftUI
import AppKit
import VaultCore

/// Draws every window with made-up contents: `DiskoVault --pictures <folder>`.
/// Debug builds only. No window is shown and no real setting is read.
@MainActor
enum Pictures {
    static func draw(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task {
            do {
                for size in [NSSize(width: 960, height: 680), NSSize(width: 760, height: 560), NSSize(width: 1920, height: 1080)] {
                    for (name, section, detail) in [("folders", VaultSection.folders, false), ("apps", .apps, false),
                                                    ("watch", .watch, false), ("watch-detail", .watch, true), ("settings", .settings, false)] {
                        let store = try posed(folder)
                        store.section = section
                        if detail { store.openWatch = store.config.watches[0].id }
                        try await picture(RootView().environmentObject(store), size, folder, "\(name)-\(Int(size.width))")
                    }
                }
                let store = try posed(folder)
                for page in 0..<4 { try await picture(OnboardingView(page: page).environmentObject(store).preferredColorScheme(.dark), nil, folder, "welcome-\(page + 1)") }
                try await picture(AddVaultSheet().environmentObject(store), nil, folder, "encrypt")
                try await picture(AddAppSheet().environmentObject(store), nil, folder, "lock-app")
                let watch = store.config.watches[0], entry = store.activity[0]
                let event = AccessEvent(watchID: watch.id, app: entry.app, access: .read, files: entry.files, date: Date())
                try await picture(AccessPanelView(event: event, watch: watch) { _ in }.padding(48).background(.gray), nil, folder, "paused")
                try await picture(PasswordPanelView(request: PanelRequest(icon: store.icon(at: "/System/Applications/Notes.app"), title: "Notes",
                    subtitle: "Notes is locked.\nEnter its password to open it.", button: "Open") { _ in nil }) { _ in }.padding(48).background(.gray),
                    nil, folder, "password")
            } catch { print("pictures failed: \(error)") }
            exit(0)
        }
    }

    private static func picture(_ view: some View, _ size: NSSize?, _ folder: URL, _ name: String) async throws {
        let hosting = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        let size = size ?? hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        hosting.setFrameSize(size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        image.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private static func posed(_ folder: URL) throws -> VaultStore {
        func app(_ name: String, _ id: String, _ path: String) -> AppIdentity { AppIdentity(key: id, name: name, path: path) }
        let safari = app("Safari", "apple:com.apple.Safari", "/Applications/Safari.app")
        let photos = app("Photos", "apple:com.apple.Photos", "/System/Applications/Photos.app")
        let terminal = app("Terminal", "apple:com.apple.Terminal", "/System/Applications/Utilities/Terminal.app")
        let sync = app("Acme Cloud Sync", "team:ACME:sync", "/Applications/Acme Cloud Sync.app")
        let backup = app("Acme Backup", "team:ACME:backup", "/System/Applications/Time Machine.app")

        var drive = WatchedFolder(name: "Footage SSD", path: "/Volumes/Footage SSD", pausesApps: true)
        drive.setRule(.readAndWrite, for: photos)
        drive.setRule(.writeOnly, for: backup)
        drive.setRule(.nothing, for: safari)
        let taxes = WatchedFolder(name: "Taxes", path: "/Users/sam/Documents/Taxes")
        var old = WatchedFolder(name: "Archive drive", path: "/Volumes/Archive")
        old.enabled = false

        var config = VaultConfig()
        config.settings.onboarded = true
        config.watches = [drive, taxes, old]
        config.vaults = [VaultRecord(name: "Contracts", sparsebundlePath: "/x/Contracts.sparsebundle", originalPath: "/x/Contracts"),
                         VaultRecord(name: "Medical records", sparsebundlePath: "/x/Medical.sparsebundle", originalPath: "/x/Medical")]
        config.lockedApps = [LockedApp(bundleIdentifier: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app"),
                             LockedApp(bundleIdentifier: "com.apple.Photos", name: "Photos", path: "/System/Applications/Photos.app")]
        func visit(_ app: AppIdentity, _ tool: String? = nil, _ access: AccessSet, _ verdict: Verdict, _ files: [String], _ count: Int,
                   _ ago: Double, paused: Bool = false) -> ActivityEntry {
            ActivityEntry(watchID: drive.id, app: app, tool: tool, access: access, verdict: verdict,
                          files: files.map { "/Volumes/Footage SSD/" + $0 }, fileCount: count, first: Date() - ago, last: Date() - ago, paused: paused)
        }
        let activity = [
            visit(sync, nil, .read, .newApp, ["Family/IMG_0412.HEIC", "Family/IMG_0413.HEIC", "Family/IMG_0414.HEIC"], 214, 60, paused: true),
            visit(terminal, "rsync", [.read, .write], .newApp, ["Reel/A001.mov", "Reel/A002.mov"], 2, 900),
            visit(backup, nil, .read, .againstRule, ["Reel/A001.mov"], 1, 1800),
            visit(photos, nil, .read, .allowed, ["Family/IMG_0001.HEIC"], 38, 4000),
            visit(.unseen, nil, .write, .unseen, ["Reel/notes.txt"], 1, 7200)
        ]
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-pictures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try VaultStore.posed(in: scratch, config: config, activity: activity, open: [config.vaults[1].id], connected: [drive.id, taxes.id])
    }
}
#endif
