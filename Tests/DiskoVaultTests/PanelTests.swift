import AppKit
import SwiftUI
import Testing
@testable import DiskoVault

/// The question has to be seen, whoever is in front. No window is put on screen.
@MainActor @Suite struct PanelTests {
    private func request(_ title: String) -> PanelRequest {
        PanelRequest(icon: nil, title: title, subtitle: "", button: "Open") { _ in nil }
    }

    @Test func theQuestionShowsWithoutDiskoVaultInFront() {
        let panel = KeyablePanel.make(Text("Locked"))
        #expect(!panel.hidesOnDeactivate)
        #expect(!panel.canHide)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey)
    }

    @Test func anAppThatQuitsTakesItsQuestionAlong() {
        var shown: [PasswordPanelView] = []
        let controller = PasswordPanelController { shown.append($0); return .make(Text("")) }
        var answers: [String] = []
        let first = controller.present(request("First")) { answers.append("first \($0)") }
        controller.present(request("Second")) { answers.append("second \($0)") }
        let third = controller.present(request("Third")) { answers.append("third \($0)") }
        #expect(shown.map(\.request.title) == ["First"])

        controller.dismiss(third)   // still waiting its turn
        controller.dismiss(first)   // on screen
        #expect(shown.map(\.request.title) == ["First", "Second"])
        shown[0].onResult(true)     // a late answer to the first is nobody's
        #expect(answers.isEmpty)
        shown[1].onResult(true)
        #expect(answers == ["second true"])

        controller.present(request("Fourth")) { _ in }
        #expect(shown.map(\.request.title) == ["First", "Second", "Fourth"])
    }
}
