import SwiftUI
import AppKit
import VaultCore

@main
struct DiskoVaultApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Disko Vault", systemImage: "lock.shield.fill") {
            MenuBarContent().environmentObject(VaultStore.shared)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// The one owner of the main window.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: RootView().environmentObject(VaultStore.shared)))
            window.title = "Disko Vault"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            // The design is dark. Without this, light mode draws dark text on it.
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 960, height: 680))
            window.center()
            window.setFrameAutosaveName("main")
            window.delegate = self
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)   // in the Dock while the window is open
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--pictures"), CommandLine.arguments.count > i + 1 {
            Pictures.draw(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        #endif
        Notifier.shared.start()
        VaultStore.shared.start()
        if !VaultStore.shared.config.settings.onboarded || VaultStore.shared.alert != nil { WindowManager.shared.show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        WindowManager.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { VaultStore.shared.stop() }
}

struct RootView: View {
    @EnvironmentObject var store: VaultStore

    var body: some View {
        Group {
            if store.config.settings.onboarded { ManagementWindow() } else { OnboardingView() }
        }
        .preferredColorScheme(.dark)
        .alert(store.alert?.title ?? "", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } }),
               presenting: store.alert) { alert in
            if let action = alert.action {
                Button(action.title) { action.run() }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { Text($0.message) }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var store: VaultStore

    var body: some View {
        Button("Open Disko Vault") { WindowManager.shared.show() }
        Divider()
        Text("\(store.config.vaults.count) vaults, \(store.openVaults.count) open")
        Text("\(store.config.lockedApps.count) locked apps")
        Text("\(store.config.watches.filter(\.enabled).count) watched folders")
        if !store.openVaults.isEmpty { Button("Lock All Vaults") { store.lockAllVaults() } }
        Divider()
        Button("Quit Disko Vault") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
