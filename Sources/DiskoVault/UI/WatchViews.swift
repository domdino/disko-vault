import SwiftUI
import AppKit
import VaultCore

struct WatchPane: View {
    @EnvironmentObject var store: VaultStore

    var body: some View {
        CardGrid {
            AddTile(symbol: "eye", label: "Watch a Folder or Drive") { if let url = chooseWatch() { store.addWatch(url) } }
            ForEach(store.config.watches) { watch in
                let (words, color) = status(watch)
                Button { store.openWatch = watch.id } label: {
                    CardFace(title: watch.name, detail: words, detailColor: color) {
                        RoundSymbol(name: watch.enabled ? "eye.fill" : "eye.slash", color: watch.enabled ? .vaultAccent : .quiet)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func status(_ watch: WatchedFolder) -> (String, Color) {
        if !watch.enabled { return ("Off", .quiet) }
        if store.watchPaths[watch.id] == nil { return ("Not connected", .quiet) }
        let new = store.newApps(watch).count
        if new > 0 { return (new == 1 ? "1 new app to look at" : "\(new) new apps to look at", .vaultWarning) }
        return ("Watching", .quiet)
    }
}

struct WatchDetail: View {
    @EnvironmentObject var store: VaultStore
    let watch: WatchedFolder
    @State private var confirmRemoval = false
    @State private var notificationsOff = false

    var body: some View {
        let new = store.newApps(watch), activity = store.activity.filter { $0.watchID == watch.id }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                header
                if notificationsOff && watch.enabled {
                    Note(text: "Notifications are off for Disko Vault, so you'll only see new apps here. Turn them on in System Settings, Notifications.",
                         symbol: "bell.slash.fill", color: .vaultWarning)
                }
                if !new.isEmpty {
                    section("New apps") {
                        ForEach(new) { entry in
                            AppRow(app: entry.app, detail: "\(AccessText.did(entry.access, files: entry.fileCount))\(entry.tool.map { ", using \($0)" } ?? "")",
                                   permission: nil) { store.setRule($0, app: entry.app, watchID: watch.id) }
                        }
                    }
                }
                section("What apps may do") {
                    if watch.rules.isEmpty {
                        Text("No app has a rule yet. New ones show up here when they open something.")
                            .font(.system(size: 12)).foregroundStyle(Color.quiet)
                    }
                    ForEach(watch.rules.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }) { rule in
                        AppRow(app: rule.app, detail: nil, permission: rule.permission) { store.setRule($0, app: rule.app, watchID: watch.id) }
                    }
                }
                section("When an app isn't allowed") {
                    SettingLine(title: "Pause it and ask me", detail: "The app freezes until you answer. By then it may already have read something.") {
                        toggle(\.pausesApps)
                    }
                    SettingLine(title: "Leave out Finder, Spotlight and Time Machine", detail: "They look at every folder on your Mac.") {
                        toggle(\.ignoresSystem)
                    }
                }
                section("Recent", trailing: activity.isEmpty ? nil : ("Clear", { store.clearActivity(watch.id) })) {
                    if activity.isEmpty { Text("Nothing yet.").font(.system(size: 12)).foregroundStyle(Color.quiet) }
                    ForEach(activity.prefix(50)) { ActivityRow(entry: $0) }
                }
                Note(text: "This catches apps that spend a second or more in the folder: syncing, uploading, copying, indexing. One that takes small files in a blink can get past. So can system services and other users' apps.")
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, Space.page).padding(.top, Space.section).padding(.bottom, Space.page)
            .frame(maxWidth: .infinity)
        }
        .task { if store.isLive { notificationsOff = await Notifier.shared.isOff() } }
        .confirmationDialog("Stop watching “\(watch.name)”?", isPresented: $confirmRemoval) {
            Button("Stop Watching", role: .destructive) { store.removeWatch(watch.id) }
        } message: { Text("Its rules and its list of visits are removed. Your files are not touched.") }
    }

    private var header: some View {
        HStack(spacing: Space.tight) {
            Button { store.openWatch = nil } label: { Image(systemName: "chevron.left") }
                .buttonStyle(IconButtonStyle()).help("Back").accessibilityLabel("Back").keyboardShortcut("[", modifiers: .command)
            VStack(alignment: .leading, spacing: 4) {
                Text(watch.name).font(.system(size: 20, weight: .bold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Text(store.watchPaths[watch.id] ?? "Not connected. Watching starts again when it is.")
                    .font(.system(size: 12)).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Show in Finder") { if let path = store.watchPaths[watch.id] { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
                    .disabled(store.watchPaths[watch.id] == nil)
                Divider()
                Button("Stop Watching…") { confirmRemoval = true }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(IconButtonStyle()).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            toggle(\.enabled).accessibilityLabel("Watch this folder")
        }
    }

    private func toggle(_ key: WritableKeyPath<WatchedFolder, Bool> & Sendable) -> some View {
        Toggle("", isOn: Binding(get: { watch[keyPath: key] }, set: { on in store.change(watch.id) { $0[keyPath: key] = on } }))
            .toggleStyle(.switch).labelsHidden().tint(.vaultAccentDeep)
    }

    private func section(_ title: String, trailing: (String, () -> Void)? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.vaultAccent).accessibilityAddTraits(.isHeader)
                Spacer()
                if let trailing {
                    Button(trailing.0, action: trailing.1).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.quiet)
                }
            }
            content()
        }
        .padding(Space.card)
        .glassCard(cornerRadius: 20)
    }
}

struct AppRow: View {
    let app: AppIdentity
    let detail: String?
    /// Nil for an app that has no rule yet.
    let permission: AppPermission?
    let choose: (AppPermission?) -> Void

    var body: some View {
        HStack(spacing: Space.tight) {
            Image(nsImage: .ofApp(at: app.path)).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(detail ?? app.path).font(.system(size: 12)).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading).help(app.path)
            Menu {
                ForEach(AppPermission.allCases, id: \.self) { option in
                    Button { choose(option) } label: {
                        if option == permission { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                    }
                }
                if permission != nil { Divider(); Button("Forget This App") { choose(nil) } }
            } label: {
                HStack(spacing: Space.row) { Text(permission?.title ?? "Choose"); Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)) }
            }
            .menuStyle(.button).buttonStyle(PillButtonStyle(filled: permission == nil)).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("What \(app.name) may do: \(permission?.title ?? "not chosen")")
        }
    }
}

struct ActivityRow: View {
    let entry: ActivityEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.tight) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(color).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(AccessText.who(entry.app, entry.tool)) \(AccessText.did(entry.access, files: entry.fileCount))\(ending)")
                    .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                Text(names).font(.system(size: 12)).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading).help(entry.files.joined(separator: "\n"))
            Text(entry.last, format: Calendar.current.isDateInToday(entry.last) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
                .font(.system(size: 12)).foregroundStyle(Color.quiet).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var names: String {
        let shown = entry.files.prefix(3).map { ($0 as NSString).lastPathComponent }
        let more = entry.fileCount - shown.count
        return shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }
    private var ending: String { entry.paused ? ". It was paused" : entry.verdict == .againstRule ? ". Not allowed" : "" }
    private var symbol: String {
        switch entry.verdict {
        case .allowed, .system: "checkmark"
        case .newApp: "questionmark.circle.fill"
        case .againstRule: "hand.raised.fill"
        case .unseen: "eye.slash"
        }
    }
    private var color: Color { entry.verdict == .allowed || entry.verdict == .unseen ? .quiet : .vaultWarning }
}
