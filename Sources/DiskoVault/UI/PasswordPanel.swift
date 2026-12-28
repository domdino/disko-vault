import SwiftUI
import AppKit
import LocalAuthentication
import VaultCore

/// Why a password didn't do it.
struct PanelFailure: Sendable {
    let message: String
    /// Only wrong passwords count toward the wait.
    let wrongPassword: Bool
    static let wrong = PanelFailure(message: "That password isn't right.", wrongPassword: true)

    init(message: String, wrongPassword: Bool) { self.message = message; self.wrongPassword = wrongPassword }
    init(_ error: any Error) {
        self.init(message: error.localizedDescription, wrongPassword: error as? VaultError == .wrongPassword)
    }
}

struct PanelRequest {
    var icon: NSImage?
    var title: String
    var subtitle: String
    var button: String
    /// Nil when the password was accepted and the work is done.
    var validate: @MainActor (String) async -> PanelFailure?
    var biometric: (@MainActor () async -> Bool)?

    init(icon: NSImage?, title: String, subtitle: String, button: String,
         validate: @escaping @MainActor (String) async -> PanelFailure?) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.button = button
        self.validate = validate
    }
}

enum Biometrics {
    static var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    static func authenticate(reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)) ?? false
    }
}

/// Borderless, but still able to take typing.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    static func floating(_ view: some View) -> KeyablePanel {
        let panel = make(view)
        panel.orderFrontRegardless()
        panel.makeKey()
        return panel
    }

    static func make(_ view: some View) -> KeyablePanel {
        // Room around the card for its shadow, which the window would cut off.
        let hosting = NSHostingView(rootView: view.preferredColorScheme(.dark).padding(48))
        let panel = KeyablePanel(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .floating
        // The app being asked about is in front, and macOS decides whether Disko
        // Vault may be: the panel shows and takes typing either way. A panel hides
        // with its app unless told not to, and nobody would then be asked.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = hosting
        panel.isReleasedWhenClosed = false
        panel.center()
        return panel
    }
}

/// One password panel at a time; the rest wait their turn.
@MainActor
final class PasswordPanelController {
    static let shared = PasswordPanelController()
    private let open: (PasswordPanelView) -> KeyablePanel
    private var panel: KeyablePanel?
    private var showing: UUID?
    private var waiting: [(id: UUID, request: PanelRequest, completion: (Bool) -> Void)] = []

    init(open: @escaping (PasswordPanelView) -> KeyablePanel = { .floating($0) }) { self.open = open }

    @discardableResult
    func present(_ request: PanelRequest, completion: @escaping (Bool) -> Void) -> UUID {
        let id = UUID()
        waiting.append((id, request, completion))
        next()
        return id
    }

    /// Nothing is left to ask: the app it was about has gone. A panel left open
    /// would keep every later one from showing.
    func dismiss(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        guard showing == id else { return }
        close()
        next()
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
        showing = nil
    }

    private func next() {
        guard panel == nil, !waiting.isEmpty else { return }
        let (id, request, completion) = waiting.removeFirst()
        showing = id
        panel = open(PasswordPanelView(request: request) { [weak self] granted in
            guard let self, showing == id else { return }
            close()
            completion(granted)
            next()
        })
    }
}

struct PasswordPanelView: View {
    let request: PanelRequest
    let onResult: (Bool) -> Void

    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var misses = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Space.section) {
            Image(nsImage: request.icon ?? NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)!)
                .resizable().scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(request.title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                Text(request.subtitle).font(.system(size: 12)).foregroundStyle(Color.quiet)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password)
                .textFieldStyle(.plain).font(.system(size: 14)).focused($focused)
                .onSubmit(submit).disabled(busy).field()
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Color.vaultWarning)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Space.row) {
                Button("Cancel") { onResult(false) }.buttonStyle(PillButtonStyle()).keyboardShortcut(.cancelAction).disabled(busy)
                if request.biometric != nil, Biometrics.isAvailable {
                    Button(action: useTouchID) { Image(systemName: "touchid") }
                        .buttonStyle(IconButtonStyle(on: true)).disabled(busy)
                        .help("Use Touch ID").accessibilityLabel("Use Touch ID")
                }
                Button(action: submit) {
                    ZStack {
                        Text(request.button).opacity(busy ? 0 : 1)
                        if busy { ProgressView().controlSize(.small) }
                    }
                }
                .buttonStyle(PillButtonStyle(filled: true)).disabled(password.isEmpty || busy)
            }
        }
        .padding(Space.page)
        .frame(width: 336)
        .glassCard(cornerRadius: 28)
        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !busy, !password.isEmpty else { return }
        busy = true
        error = nil
        Task {
            // Guessing gets slower: nothing for three tries, then up to 30 seconds.
            if misses >= 3 { try? await Task.sleep(for: .seconds(min(30, 1 << (misses - 2)))) }
            let failure = await request.validate(password)
            busy = false
            guard let failure else { onResult(true); return }
            if failure.wrongPassword { misses += 1; password = "" }
            error = failure.message
            AccessibilityNotification.Announcement(failure.message).post()
            focused = true
        }
    }

    private func useTouchID() {
        guard let biometric = request.biometric else { return }
        Task { if await biometric() { onResult(true) } }
    }
}
