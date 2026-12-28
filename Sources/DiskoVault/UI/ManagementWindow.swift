import SwiftUI
import AppKit
import VaultCore

enum VaultSection: String, CaseIterable, Identifiable {
    case folders = "Folders", apps = "Apps", watch = "Watch", settings = "Settings"
    var id: String { rawValue }
}

struct ManagementWindow: View {
    @EnvironmentObject var store: VaultStore

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 0) {
                topBar
                Group {
                    switch store.section {
                    case .folders: FoldersPane()
                    case .apps: AppsPane()
                    case .watch:
                        if let watch = store.watch(store.openWatch) { WatchDetail(watch: watch) } else { WatchPane() }
                    case .settings: SettingsPane()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Label(toast, systemImage: "checkmark.circle.fill").font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, Space.card).frame(height: 40).glassCard(cornerRadius: 20)
                    .padding(.bottom, Space.page)
            }
        }
    }

    private var topBar: some View {
        ZStack {
            HStack(spacing: 4) {
                ForEach([VaultSection.folders, .apps, .watch]) { section in
                    let on = store.section == section
                    Button { store.openWatch = nil; store.section = section } label: {
                        Text(section.rawValue).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(on ? .white : Color.quiet)
                            .padding(.horizontal, Space.section).frame(height: 28)
                            .background(Capsule().fill(.white.opacity(on ? 0.16 : 0)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(4)
            .background(Capsule().fill(.black.opacity(0.24)))
            HStack {
                Spacer()
                Button { store.section = .settings } label: { Image(systemName: "gearshape.fill") }
                    .buttonStyle(IconButtonStyle(on: store.section == .settings))
                    .help("Settings").accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, Space.page).padding(.vertical, Space.tight)
    }
}

/// Cards of one size, as many to a row as fit.
struct CardGrid<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: Space.section)], spacing: Space.section) { content }
                .padding(.horizontal, Space.page).padding(.top, Space.section).padding(.bottom, Space.page)
        }
    }
}

struct CardFace<Icon: View>: View {
    let title: String
    let detail: String
    var detailColor = Color.quiet
    @ViewBuilder var icon: Icon
    var body: some View {
        VStack(spacing: Space.tight) {
            icon.frame(width: 56, height: 56).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 12)).foregroundStyle(detailColor).lineLimit(1)
            }
        }
        .padding(.horizontal, Space.section)
        .frame(maxWidth: .infinity).frame(height: 152)
        .glassCard()
        .contentShape(RoundedRectangle(cornerRadius: Space.cardRadius))
    }
}

struct RoundSymbol: View {
    let name: String
    var color = Color.vaultAccent
    var body: some View {
        Image(systemName: name).font(.system(size: 22, weight: .medium)).foregroundStyle(color)
            .frame(width: 56, height: 56).background(Circle().fill(.white.opacity(0.1)))
    }
}

struct AddTile: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Space.tight) {
                Image(systemName: symbol).font(.system(size: 24, weight: .light)).foregroundStyle(Color.vaultAccent).accessibilityHidden(true)
                Text(label).font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 152)
            .background(RoundedRectangle(cornerRadius: Space.cardRadius).fill(.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: Space.cardRadius)
                .strokeBorder(.white.opacity(0.24), style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
            .contentShape(RoundedRectangle(cornerRadius: Space.cardRadius))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Folders

struct FoldersPane: View {
    @EnvironmentObject var store: VaultStore
    @State private var adding = false

    var body: some View {
        CardGrid {
            AddTile(symbol: "folder.badge.plus", label: "Encrypt a Folder") { adding = true }
            ForEach(store.config.vaults) { VaultCard(vault: $0) }
        }
        .sheet(isPresented: $adding) { AddVaultSheet() }
    }
}

struct VaultCard: View {
    @EnvironmentObject var store: VaultStore
    let vault: VaultRecord

    var body: some View {
        let open = store.openVaults[vault.id] != nil, busy = store.busyVaults.contains(vault.id)
        Button { if open { store.lock(vault) } else { store.unlock(vault) } } label: {
            CardFace(title: vault.name, detail: busy ? "Locking…" : open ? "Open. Click to lock" : "Encrypted. Click to open",
                     detailColor: open ? .vaultWarning : .quiet) {
                RoundSymbol(name: open ? "lock.open.fill" : "lock.fill", color: open ? .vaultWarning : .vaultAccent)
            }
        }
        .buttonStyle(.plain).disabled(busy)
        .overlay(alignment: .topTrailing) {
            Menu { actions(open) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(IconButtonStyle()).menuIndicator(.hidden).fixedSize()
                .padding(Space.row).accessibilityLabel("More for \(vault.name)")
        }
        .contextMenu { actions(open) }
    }

    @ViewBuilder private func actions(_ open: Bool) -> some View {
        if open {
            Button("Show in Finder") { store.reveal(vault) }
            Button("Lock") { store.lock(vault) }
        } else {
            Button("Open…") { store.unlock(vault) }
        }
        Divider()
        Button("Put Back, Not Encrypted…") { store.unseal(vault) }
    }
}

// MARK: - Apps

struct AppsPane: View {
    @EnvironmentObject var store: VaultStore
    @State private var adding = false

    var body: some View {
        CardGrid {
            AddTile(symbol: "plus.app", label: "Lock an App") { adding = true }
            ForEach(store.config.lockedApps) { app in
                CardFace(title: app.name, detail: "Asks for its password") {
                    Image(nsImage: store.icon(at: app.path)).resizable().scaledToFit()
                }
                .accessibilityElement(children: .combine)
                .overlay(alignment: .topTrailing) {
                    Menu { Button("Remove Lock…") { store.removeLock(app) } } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.button).buttonStyle(IconButtonStyle()).menuIndicator(.hidden).fixedSize()
                        .padding(Space.row).accessibilityLabel("More for \(app.name)")
                }
                .contextMenu { Button("Remove Lock…") { store.removeLock(app) } }
            }
        }
        .sheet(isPresented: $adding) { AddAppSheet() }
    }
}
