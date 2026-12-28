import SwiftUI
import AppKit
import ServiceManagement
import VaultCore

enum LockError: LocalizedError {
    case notAnApp, noBundleID, systemApp, alreadyLocked

    var errorDescription: String? {
        switch self {
        case .notAnApp: "Choose an app."
        case .noBundleID: "That app doesn't say who it is, so it can't be locked."
        case .systemApp: "macOS needs that app to run. Locking it would lock you out."
        case .alreadyLocked: "That app is already locked."
        }
    }
}

/// Something the user has to read, with an action when there is one.
struct Alert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var action: (title: String, run: @MainActor () -> Void)?
}

/// The one source of truth: settings, locks, vaults and watches.
@MainActor
final class VaultStore: ObservableObject {
    static let shared = VaultStore()

    @Published private(set) var config: VaultConfig
    /// Open vaults and where they are mounted.
    @Published private(set) var openVaults: [UUID: URL] = [:]
    /// Vaults being locked, opened or restored.
    @Published private(set) var busyVaults: Set<UUID> = []
    @Published private(set) var activity: [ActivityEntry]
    /// Watched folders that are here now, and their paths.
    @Published private(set) var watchPaths: [UUID: String] = [:]
    @Published var toast: String?
    @Published var alert: Alert?
    /// The watch whose page is open.
    @Published var openWatch: UUID?
    @Published var section: VaultSection = .folders

    /// False for a store that is only drawn.
    private(set) var isLive = false
    private let files: ConfigStore
    private let activityStore: ActivityStore
    private let pauses: PauseKeeper
    private let monitor: AppLockMonitor
    private var engine: WatchEngine
    private var watcher: AccessWatcher?
    private var observers: [any NSObjectProtocol] = []
    private var toastTask: Task<Void, Never>?
    private var activityTask: Task<Void, Never>?
    /// How the user is asked and told. Tests answer in their place.
    var askAccess: (AccessEvent, WatchedFolder, @escaping (AccessChoice) -> Void) -> Void = {
        AccessPanelController.shared.ask($0, watch: $1, answer: $2)
    }
    var tellAccess: (String, String, UUID, String) -> Void = {
        Notifier.shared.notifyAccess(title: $0, body: $1, watchID: $2, appKey: $3)
    }
    /// Processes frozen by a watch, until the user answers.
    private var frozen: [String: Set<Int32>] = [:]
    /// Apps let through for a while, and until when.
    private var passes: [String: Date] = [:]

    init(files: ConfigStore = .standard) {
        self.files = files
        activityStore = ActivityStore(directory: files.directory)
        pauses = PauseKeeper(directory: files.directory)
        monitor = AppLockMonitor(pauses: pauses)
        engine = WatchEngine(activity: activityStore.load())
        activity = engine.activity
        switch files.load() {
        case .ok(let loaded): config = loaded
        case .unreadable(let kept):
            config = VaultConfig()
            alert = Alert(title: "Your settings couldn't be read",
                          message: "Your vaults are safe: they are files on your disk. " + (kept.map {
                              "The old settings were kept as “\($0.lastPathComponent)”." } ?? "The old settings are still in place."))
        }
    }

    /// Everything that reaches outside the app. Not run for previews and pictures.
    func start() {
        isLive = true
        pauses.recover()
        monitor.onChallenge = { [weak self] app, done in
            guard let self else { done(false); return {} }
            return challenge(app, done)
        }
        applyLocks()
        monitor.start()

        let watcher = AccessWatcher { [weak self] event in
            Task { @MainActor in self?.saw(event) }
        }
        self.watcher = watcher
        Notifier.shared.onAccessAnswer = { [weak self] in self?.answer(watchID: $0, appKey: $1, $2) }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.volumesChanged() }
            })
        }
        volumesChanged()
    }

    /// Nothing may stay frozen after Disko Vault has gone.
    func stop() {
        pauses.resumeAll()
        activityTask?.cancel()
        try? activityStore.save(engine.activity)
    }

    // MARK: Saving

    func update(_ change: (inout VaultConfig) -> Void) {
        change(&config)
        do { try files.save(config) } catch {
            alert = Alert(title: "Your settings couldn't be saved", message: error.localizedDescription)
        }
        applyLocks()
    }

    private func applyLocks() { monitor.setLocked(Set(config.lockedApps.map(\.bundleIdentifier))) }

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { toast = nil }
        }
    }

    private func show(_ error: any Error, _ title: String) { alert = Alert(title: title, message: error.localizedDescription) }

    // MARK: App locks

    func lockApp(at url: URL, password: String) async throws {
        guard url.pathExtension == "app", let bundle = Bundle(url: url) else { throw LockError.notAnApp }
        guard let id = bundle.bundleIdentifier else { throw LockError.noBundleID }
        guard !AppLockMonitor.blocklist.contains(id) else { throw LockError.systemApp }
        guard !config.lockedApps.contains(where: { $0.bundleIdentifier == id }) else { throw LockError.alreadyLocked }
        // The password first: a lock whose password was never saved can't be opened.
        try await Task.detached { try SecretStore.setAppPassword(bundleID: id, password: password) }.value
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        update { $0.lockedApps.append(LockedApp(bundleIdentifier: id, name: name, path: url.path)) }
    }

    func removeLock(_ app: LockedApp) {
        ask(icon: icon(at: app.path), title: app.name, subtitle: "Enter its password to remove the lock.", button: "Remove Lock",
            bundleID: app.bundleIdentifier, reason: "remove the lock on \(app.name)") { [self] allowed in
            guard allowed else { return }
            SecretStore.removeAppPassword(bundleID: app.bundleIdentifier)
            update { $0.lockedApps.removeAll { $0.id == app.id } }
        }
    }

    private func challenge(_ app: NSRunningApplication, _ done: @escaping (Bool) -> Void) -> () -> Void {
        let name = app.localizedName ?? "This app"
        return ask(icon: app.icon, title: name, subtitle: "\(name) is locked.\nEnter its password to open it.", button: "Open",
            bundleID: app.bundleIdentifier ?? "", reason: "open \(name)", done)
    }

    @discardableResult
    private func ask(icon: NSImage?, title: String, subtitle: String, button: String, bundleID: String, reason: String,
                     _ done: @escaping (Bool) -> Void) -> () -> Void {
        var request = PanelRequest(icon: icon, title: title, subtitle: subtitle, button: button) { password in
            let right = await Task.detached { SecretStore.verifyAppPassword(bundleID: bundleID, password: password) }.value
            return right ? nil : PanelFailure.wrong
        }
        if config.settings.biometricsEnabled {
            request.biometric = { await Biometrics.authenticate(reason: reason) }
        }
        let id = PasswordPanelController.shared.present(request, completion: done)
        return { PasswordPanelController.shared.dismiss(id) }
    }

    // MARK: Vaults

    func seal(_ url: URL, name: String, password: String, remember: Bool) async throws {
        let sealed = try await Task.detached(priority: .userInitiated) {
            try VaultManager.sealFolder(at: url, name: name, password: password, rememberPassword: remember)
        }.value
        var record = sealed.record
        if remember {
            do { try SecretStore.setVaultPassword(vaultID: record.id, password: password) } catch {
                record.rememberPassword = false
                alert = Alert(title: "The vault is ready, without Touch ID",
                              message: "Its password couldn't be kept in your Keychain, so you'll type it each time.")
            }
        }
        update { $0.vaults.append(record) }
        if let leftover = sealed.leftover {
            alert = Alert(title: "Some of the original is still there",
                          message: "The vault holds everything, but macOS didn't let Disko Vault remove all of “\(leftover.lastPathComponent)”. Those files are not encrypted.",
                          action: ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([leftover]) }))
        } else {
            flash("“\(record.name)” is encrypted and locked")
        }
    }

    func unlock(_ record: VaultRecord) {
        var request = PanelRequest(icon: folderIcon, title: record.name,
                                   subtitle: "Enter this vault's password to open it.", button: "Open") { [self] password in
            await open(record, password)
        }
        if record.rememberPassword && config.settings.biometricsEnabled {
            request.biometric = { [self] in
                guard await Biometrics.authenticate(reason: "open \(record.name)"),
                      let password = SecretStore.vaultPassword(vaultID: record.id) else { return false }
                return await open(record, password) == nil
            }
        }
        PasswordPanelController.shared.present(request) { _ in }
    }

    private func open(_ record: VaultRecord, _ password: String) async -> PanelFailure? {
        do {
            let mount = try await Task.detached { try VaultManager.unlock(record, password: password) }.value
            openVaults[record.id] = mount
            NSWorkspace.shared.activateFileViewerSelecting([mount])
            return nil
        } catch { return PanelFailure(error) }
    }

    func reveal(_ record: VaultRecord) {
        if let mount = openVaults[record.id] { NSWorkspace.shared.open(mount) }
    }

    func lock(_ record: VaultRecord, force: Bool = false) {
        guard busyVaults.insert(record.id).inserted else { return }
        Task {
            defer { busyVaults.remove(record.id) }
            do {
                try await Task.detached { try VaultManager.lock(record, force: force) }.value
                openVaults[record.id] = nil
            } catch VaultError.busy {
                alert = Alert(title: "“\(record.name)” is still in use",
                              message: "An app has files in it open. Close them first, or lock it now and lose what hasn't been saved.",
                              action: ("Lock Anyway", { self.lock(record, force: true) }))
            } catch { show(error, "“\(record.name)” couldn't be locked") }
        }
    }

    func lockAllVaults() { config.vaults.filter { openVaults[$0.id] != nil }.forEach { lock($0) } }

    func unseal(_ record: VaultRecord) {
        let request = PanelRequest(
            icon: folderIcon, title: record.name,
            subtitle: "Put this folder back where it was, no longer encrypted. Enter its password to confirm.", button: "Put Back",
            validate: { [weak self] password in
                do {
                    let restored = try await Task.detached(priority: .userInitiated) {
                        try VaultManager.unseal(record, password: password)
                    }.value
                    guard let self else { return nil }
                    SecretStore.removeVaultPassword(vaultID: record.id)
                    openVaults[record.id] = nil
                    update { $0.vaults.removeAll { $0.id == record.id } }
                    NSWorkspace.shared.activateFileViewerSelecting([restored])
                    flash("“\(record.name)” is back in its folder")
                    return nil
                } catch { return PanelFailure(error) }
            })
        PasswordPanelController.shared.present(request) { _ in }
    }

    private func refreshVaults() {
        let vaults = config.vaults
        Task { openVaults = await Task.detached { VaultManager.openVaults(vaults) }.value }
    }

    // MARK: Watches

    func addWatch(_ url: URL) {
        let watch = WatchedFolder.forItem(at: url)
        if let same = config.watches.first(where: { $0.path == watch.path }) {
            openWatch = same.id
            return
        }
        update { $0.watches.append(watch) }
        Notifier.shared.requestAuthorization()
        openWatch = watch.id
        refreshWatches()
    }

    func watch(_ id: UUID?) -> WatchedFolder? { config.watches.first { $0.id == id } }

    func change(_ id: UUID, _ edit: (inout WatchedFolder) -> Void) {
        update { config in
            if let i = config.watches.firstIndex(where: { $0.id == id }) { edit(&config.watches[i]) }
        }
        refreshWatches()
        // A file an app already holds open is judged by the new rule too.
        watcher?.lookAgain()
    }

    func removeWatch(_ id: UUID) {
        letGo { $0.hasPrefix(id.uuidString) }
        openWatch = nil
        update { $0.watches.removeAll { $0.id == id } }
        engine.clear(watchID: id)
        activityChanged()
        refreshWatches()
    }

    func setRule(_ permission: AppPermission?, app: AppIdentity, watchID: UUID) {
        change(watchID) { $0.setRule(permission, for: app) }
        engine.forgetNotices(watchID: watchID, app: app)
        let key = frozenKey(watchID, app.key)
        passes[key] = nil
        letGo { $0 == key }
    }

    func clearActivity(_ id: UUID) {
        engine.clear(watchID: id)
        activityChanged()
    }

    /// Apps with no rule that came by, the newest first, each once.
    func newApps(_ watch: WatchedFolder) -> [ActivityEntry] {
        var seen: Set<String> = []
        return activity.filter {
            $0.watchID == watch.id && $0.verdict == .newApp && watch.rule(for: $0.app) == nil && seen.insert($0.app.key).inserted
        }
    }

    private func volumesChanged() {
        refreshVaults()
        refreshWatches()
    }

    private func refreshWatches() {
        let watches = config.watches
        Task {
            // Off the main thread: a sleeping drive can take seconds to answer.
            let paths = await Task.detached {
                let volumes = Volumes.mounted()
                return Dictionary(uniqueKeysWithValues: watches.compactMap { watch in
                    watch.currentPath(volumes: volumes).map { (watch.id, $0) }
                })
            }.value
            guard watches == config.watches else { return }   // a newer change has its own turn
            watchPaths = paths
            watcher?.watch(watches.filter(\.enabled).compactMap { watch in paths[watch.id].map { (watch, $0) } })
        }
    }

    private func frozenKey(_ watchID: UUID, _ appKey: String) -> String { "\(watchID.uuidString)|\(appKey)" }

    private func letGo(_ matching: (String) -> Bool) {
        for (key, pids) in frozen where matching(key) {
            pids.forEach(pauses.resume)
            frozen[key] = nil
        }
    }

    func saw(_ event: AccessEvent) {
        guard let watch = watch(event.watchID), let outcome = engine.handle(event, in: watch) else { return }
        defer { activityChanged() }
        let key = frozenKey(watch.id, event.app.key)
        if let until = passes[key], until > event.date { return }
        if outcome.pause, PauseKeeper.mayPause(event.app, tool: event.tool) {
            let stopped = event.pids.filter { pauses.pause($0) }
            if !stopped.isEmpty {
                engine.markPaused(outcome.entry.id)
                let first = frozen[key] == nil
                frozen[key, default: []].formUnion(stopped)
                if first { askAccess(event, watch) { [weak self] in self?.decide(event, watch, $0) } }
                return
            }
        }
        if outcome.notify {
            let text = AccessText.notice(app: event.app, tool: event.tool, access: event.access,
                                         files: outcome.entry.fileCount, watch: watch, verdict: outcome.entry.verdict)
            tellAccess(text.title, text.body, watch.id, event.app.key)
        }
    }

    private func decide(_ event: AccessEvent, _ watch: WatchedFolder, _ choice: AccessChoice) {
        let key = frozenKey(watch.id, event.app.key)
        switch choice {
        case .allow(let permission): setRule(permission, app: event.app, watchID: watch.id)
        case .awhile:
            passes[key] = Date() + 10 * 60
            letGo { $0 == key }
        case .quit:
            let pids = frozen[key] ?? []
            setRule(.nothing, app: event.app, watchID: watch.id)
            for pid in pids {
                if let app = NSRunningApplication(processIdentifier: pid) { app.terminate() } else { kill(pid, SIGTERM) }
            }
        }
    }

    private func answer(watchID: UUID, appKey: String, _ answer: Notifier.Answer) {
        guard let app = activity.first(where: { $0.watchID == watchID && $0.app.key == appKey })?.app, watch(watchID) != nil else { return }
        switch answer {
        case .allow: setRule(.readAndWrite, app: app, watchID: watchID)
        case .block: setRule(.nothing, app: app, watchID: watchID)
        case .open:
            section = .watch
            openWatch = watchID
            WindowManager.shared.show()
        }
    }

    private func activityChanged() {
        activity = engine.activity
        guard activityTask == nil else { return }
        activityTask = Task {
            try? await Task.sleep(for: .seconds(3))
            let entries = engine.activity, store = activityStore
            activityTask = nil
            await Task.detached { try? store.save(entries) }.value
        }
    }

    // MARK: Settings

    /// What macOS says, not what was last asked for.
    var loginItem: SMAppService.Status { SMAppService.mainApp.status }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            update { $0.settings.launchAtLogin = on }
        } catch { show(error, "Start at login couldn't be changed") }
    }

    #if DEBUG
    /// A store with made-up contents, for looking at the windows. Touches nothing outside `directory`.
    static func posed(in directory: URL, config: VaultConfig, activity: [ActivityEntry], open: Set<UUID> = [],
                      connected: Set<UUID>) throws -> VaultStore {
        let files = ConfigStore(directory: directory)
        try files.save(config)
        try ActivityStore(directory: directory).save(activity)
        let store = VaultStore(files: files)
        for id in open { store.openVaults[id] = directory }
        for watch in config.watches where connected.contains(watch.id) { store.watchPaths[watch.id] = watch.path }
        return store
    }
    #endif

    // MARK: Pictures

    func icon(at path: String) -> NSImage { .ofApp(at: path) }
    var folderIcon: NSImage { NSWorkspace.shared.icon(for: .folder) }
}

/// The sentences about who opened what.
enum AccessText {
    static func who(_ app: AppIdentity, _ tool: String?) -> String { tool.map { "\(app.name) (using \($0))" } ?? app.name }

    static func did(_ access: AccessSet, files: Int) -> String { "\(access.verb) \(files == 1 ? "1 file" : "\(files) files")" }

    static func notice(app: AppIdentity, tool: String?, access: AccessSet, files: Int, watch: WatchedFolder,
                       verdict: Verdict) -> (title: String, body: String) {
        let what = "\(who(app, tool)) \(did(access, files: files))"
        guard verdict == .againstRule, let rule = watch.rule(for: app) else {
            return ("New app in “\(watch.name)”", "\(what). Is that all right?")
        }
        return ("Not allowed in “\(watch.name)”", "\(what). You set it to: \(rule.permission.title.lowercased()).")
    }
}
