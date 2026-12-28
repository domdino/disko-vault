import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ServiceManagement
import VaultCore

@MainActor private func choose(_ prompt: String, _ message: String, _ set: (NSOpenPanel) -> Void) -> URL? {
    let panel = NSOpenPanel()
    panel.prompt = prompt
    panel.message = message
    set(panel)
    return panel.runModal() == .OK ? panel.url : nil
}

@MainActor func chooseFolder() -> URL? {
    choose("Choose", "Choose a folder to encrypt.") { $0.canChooseDirectories = true; $0.canChooseFiles = false }
}

@MainActor func chooseWatch() -> URL? {
    choose("Watch", "Choose a folder or a whole drive.") {
        $0.canChooseDirectories = true
        $0.canChooseFiles = false
        $0.directoryURL = URL(fileURLWithPath: "/Volumes")
    }
}

@MainActor func chooseApp() -> URL? {
    choose("Choose", "Choose an app to put a password on.") {
        $0.allowedContentTypes = [.application]
        $0.directoryURL = URL(fileURLWithPath: "/Applications")
    }
}

struct VaultSecureField: View {
    let placeholder: String
    @Binding var text: String
    @State private var shown = false

    var body: some View {
        HStack(spacing: Space.row) {
            Group { if shown { TextField(placeholder, text: $text) } else { SecureField(placeholder, text: $text) } }
                .textFieldStyle(.plain).font(.system(size: 14))
            Button { shown.toggle() } label: { Image(systemName: shown ? "eye.slash" : "eye").foregroundStyle(Color.quiet) }
                .buttonStyle(.plain).accessibilityLabel(shown ? "Hide password" : "Show password")
        }
        .field()
    }
}

private struct Sheet<Content: View>: View {
    let title: String
    let action: String
    let ready: Bool
    let busy: Bool
    let error: String?
    let run: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            Text(title).font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
            content
            if let error { Note(text: error, symbol: "exclamationmark.triangle.fill", color: .vaultWarning) }
            HStack(spacing: Space.row) {
                if busy { ProgressView().controlSize(.small); Text("Copying and checking every file…").font(.system(size: 12)).foregroundStyle(Color.quiet) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PillButtonStyle()).keyboardShortcut(.cancelAction).disabled(busy)
                Button(action, action: run).buttonStyle(PillButtonStyle(filled: true)).keyboardShortcut(.defaultAction).disabled(!ready || busy)
            }
        }
        .padding(Space.page)
        .frame(width: 480)
        .background(AuroraBackground())
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(busy)
    }
}

private struct PickButton: View {
    let icon: NSImage?
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.row) {
                if let icon { Image(nsImage: icon).resizable().frame(width: 24, height: 24) }
                Text(label).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Color.quiet)
            }
            .field().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PasswordPair: View {
    @Binding var password: String
    @Binding var again: String
    var body: some View {
        VaultSecureField(placeholder: "Password", text: $password)
        VaultSecureField(placeholder: "Password again", text: $again)
        if !again.isEmpty && password != again { Text("These don't match yet.").font(.system(size: 12)).foregroundStyle(Color.vaultWarning) }
    }
}

struct AddVaultSheet: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var name = ""
    @State private var password = ""
    @State private var again = ""
    @State private var remember = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Sheet(title: "Encrypt a Folder", action: "Encrypt",
              ready: folder != nil && FolderRules.cleanName(name) != nil && !password.isEmpty && password == again,
              busy: busy, error: error, run: seal) {
            PickButton(icon: folder.map { store.icon(at: $0.path) }, label: folder?.lastPathComponent ?? "Choose a folder…", action: pick)
            TextField("Vault name", text: $name).textFieldStyle(.plain).font(.system(size: 14)).field()
            PasswordPair(password: $password, again: $again)
            if Biometrics.isAvailable {
                SettingLine(title: "Open with Touch ID", detail: "Keeps the password in your Keychain.") {
                    Toggle("", isOn: $remember).toggleStyle(.switch).labelsHidden().tint(.vaultAccentDeep)
                }
            }
            Note(text: "Write the password down somewhere safe. Without it, nobody can open this vault, and we can't help.",
                 symbol: "exclamationmark.triangle.fill", color: .vaultWarning)
        }
        .disabled(busy)
    }

    private func pick() {
        guard let url = chooseFolder() else { return }
        error = FolderRules.refusal(toSeal: url)
        guard error == nil else { return }
        folder = url
        if name.isEmpty { name = url.lastPathComponent }
    }

    private func seal() {
        guard let folder else { return }
        busy = true
        error = nil
        Task {
            do {
                try await store.seal(folder, name: name, password: password, remember: remember)
                dismiss()
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

struct AddAppSheet: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @State private var app: URL?
    @State private var password = ""
    @State private var again = ""
    @State private var error: String?

    var body: some View {
        Sheet(title: "Lock an App", action: "Lock", ready: app != nil && !password.isEmpty && password == again,
              busy: false, error: error, run: lock) {
            PickButton(icon: app.map { store.icon(at: $0.path) }, label: app?.deletingPathExtension().lastPathComponent ?? "Choose an app…") {
                if let url = chooseApp() { app = url }
            }
            PasswordPair(password: $password, again: $again)
            Note(text: "This keeps snoopers out while Disko Vault is running. It isn't encryption.")
        }
    }

    private func lock() {
        guard let app else { return }
        Task {
            do { try await store.lockApp(at: app, password: password); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct SettingsPane: View {
    @EnvironmentObject var store: VaultStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                Text("Settings").font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: Space.section) {
                    SettingLine(title: "Start at login", detail: store.loginItem == .requiresApproval
                        ? "macOS is waiting for your OK in System Settings, General, Login Items."
                        : "App locks and watches only work while Disko Vault is running.") {
                        Toggle("", isOn: Binding(get: { store.loginItem == .enabled || store.loginItem == .requiresApproval },
                                                 set: { store.setLaunchAtLogin($0) }))
                            .toggleStyle(.switch).labelsHidden().tint(.vaultAccentDeep)
                    }
                    Divider()
                    SettingLine(title: "Touch ID", detail: "Offer it where a password is asked for.") {
                        Toggle("", isOn: Binding(get: { store.config.settings.biometricsEnabled },
                                                 set: { on in store.update { $0.settings.biometricsEnabled = on } }))
                            .toggleStyle(.switch).labelsHidden().tint(.vaultAccentDeep)
                    }
                }
                .padding(Space.card).glassCard(cornerRadius: 20)
                VStack(alignment: .leading, spacing: Space.tight) {
                    Text("What each part can do").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.vaultAccent)
                    Text("**Folders** are encrypted with AES-256. Without the password they can't be read, on any Mac.")
                    Text("**Apps** are held back by Disko Vault while it runs. Somebody who quits it gets past.")
                    Text("**Watch** notices apps that spend a second or more in your files, and can pause them. It sees an app after it has opened a file, so it can't stop the first read, and a very quick one can get past.")
                }
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.card).glassCard(cornerRadius: 20)
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, Space.page).padding(.top, Space.section).padding(.bottom, Space.page)
            .frame(maxWidth: .infinity)
        }
    }
}
