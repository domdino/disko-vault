import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject var store: VaultStore
    @State var page = 0

    private struct Page { let symbol, title, body: String }
    private let pages = [
        Page(symbol: "lock.shield.fill", title: "Welcome to Disko Vault",
             body: "Encrypt folders, put a password on apps, and see which apps open your files. All of it stays on this Mac."),
        Page(symbol: "folder.fill", title: "Folders, really encrypted",
             body: "A protected folder becomes an AES-256 encrypted vault that can't be read without its password, on this Mac or any other. If you lose the password, the files are gone for good."),
        Page(symbol: "app.badge.fill", title: "A password on apps",
             body: "A locked app asks for its password each time it opens. This keeps snoopers out. It won't stop somebody who knows how to quit Disko Vault."),
        Page(symbol: "eye.fill", title: "See who opens your files",
             body: "Choose a folder or a drive. When an app you haven't allowed reads or changes something in it, Disko Vault tells you, and can pause that app until you decide.")
    ]

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: Space.section) {
                Spacer()
                Image(systemName: pages[page].symbol).font(.system(size: 56)).foregroundStyle(Color.vaultAccent)
                    .frame(height: 72).accessibilityHidden(true)
                Text(pages[page].title).font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(pages[page].body).font(.system(size: 14)).foregroundStyle(Color.quiet)
                    .multilineTextAlignment(.center).frame(width: 440).fixedSize(horizontal: false, vertical: true)
                Spacer()
                HStack(spacing: Space.row) {
                    if page > 0 { Button("Back") { page -= 1 }.buttonStyle(PillButtonStyle()) }
                    Button(page == pages.count - 1 ? "Get Started" : "Continue", action: next)
                        .buttonStyle(PillButtonStyle(filled: true)).keyboardShortcut(.defaultAction)
                }
                Text("\(page + 1) of \(pages.count)").font(.system(size: 12)).foregroundStyle(Color.quiet)
            }
            .padding(Space.page)
        }
        .frame(width: 640, height: 520)
    }

    private func next() {
        guard page == pages.count - 1 else { page += 1; return }
        store.setLaunchAtLogin(true)
        store.update { $0.settings.onboarded = true }
    }
}
