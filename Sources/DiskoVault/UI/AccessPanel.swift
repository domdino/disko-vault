import SwiftUI
import AppKit
import VaultCore

enum AccessChoice {
    case allow(AppPermission)
    /// Let it go on for ten minutes, with no rule.
    case awhile
    case quit
}

/// Asks about an app that was frozen in a watched folder. One at a time.
@MainActor
final class AccessPanelController {
    static let shared = AccessPanelController()
    private var panel: KeyablePanel?
    private var waiting: [(AccessEvent, WatchedFolder, (AccessChoice) -> Void)] = []

    func ask(_ event: AccessEvent, watch: WatchedFolder, answer: @escaping (AccessChoice) -> Void) {
        waiting.append((event, watch, answer))
        next()
    }

    private func next() {
        guard panel == nil, !waiting.isEmpty else { return }
        let (event, watch, answer) = waiting.removeFirst()
        panel = .floating(AccessPanelView(event: event, watch: watch) { [weak self] choice in
            guard let self, panel != nil else { return }
            panel?.orderOut(nil)
            panel = nil
            answer(choice)
            next()
        })
    }
}

struct AccessPanelView: View {
    let event: AccessEvent
    let watch: WatchedFolder
    let answer: (AccessChoice) -> Void

    var body: some View {
        VStack(spacing: Space.section) {
            Image(nsImage: .ofApp(at: event.app.path))
                .resizable().scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("\(event.app.name) is paused").font(.system(size: 17, weight: .semibold)).lineLimit(2)
                Text("It \(AccessText.did(event.access, files: event.files.count)) in “\(watch.name)”\(event.tool.map { ", using \($0)" } ?? "").")
                    .font(.system(size: 12)).foregroundStyle(Color.quiet)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(event.files.prefix(3), id: \.self) { file in
                    Text((file as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).help(file)
                }
                if event.files.count > 3 { Text("and \(event.files.count - 3) more").foregroundStyle(Color.quiet) }
            }
            .font(.system(size: 12, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.tight)
            .background(RoundedRectangle(cornerRadius: Space.fieldRadius).fill(.black.opacity(0.2)))
            VStack(spacing: Space.row) {
                HStack(spacing: Space.row) {
                    Button("Quit It") { answer(.quit) }.buttonStyle(PillButtonStyle())
                        .help("Quit it, and keep it out of this folder from now on")
                    Button("Allow 10 Minutes") { answer(.awhile) }.buttonStyle(PillButtonStyle()).keyboardShortcut(.cancelAction)
                }
                Menu {
                    ForEach([AppPermission.readAndWrite, .readOnly, .writeOnly], id: \.self) { permission in
                        Button(permission.title) { answer(.allow(permission)) }
                    }
                } label: { Text("Always Allow…") }
                    .menuStyle(.button).buttonStyle(PillButtonStyle(filled: true)).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(Space.page)
        .frame(width: 336)
        .glassCard(cornerRadius: 28)
        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
    }
}
