import SwiftUI
import AppKit

extension NSImage {
    /// An app's icon, or the plain app icon when it is no longer there.
    static func ofApp(at path: String) -> NSImage {
        FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : NSWorkspace.shared.icon(for: .application)
    }
}

extension Color {
    static let vaultAccent = Color(red: 0.70, green: 0.64, blue: 1.0)
    static let vaultAccent2 = Color(red: 0.85, green: 0.63, blue: 1.0)
    /// Behind white words: 5.6 to 1.
    static let vaultAccentDeep = Color(red: 0.42, green: 0.34, blue: 0.86)
    static let vaultWarning = Color(red: 1.0, green: 0.73, blue: 0.40)
    static let quiet = Color.white.opacity(0.68)
}

/// One set of distances for every window.
enum Space {
    static let row: CGFloat = 8, tight: CGFloat = 12, section: CGFloat = 16, card: CGFloat = 20, page: CGFloat = 28
    static let cardRadius: CGFloat = 24, fieldRadius: CGFloat = 12
}

/// Liquid Glass on macOS 26 and later, material before, and plain where the user asked for less transparency.
struct GlassCard: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if reduceTransparency { shape.fill(Color(red: 0.16, green: 0.12, blue: 0.24)) }
                else if #available(macOS 26.0, *) { shape.fill(.clear).glassEffect(.regular, in: shape) }
                else { shape.fill(.ultraThinMaterial) }
            }
            .overlay { shape.strokeBorder(.white.opacity(0.12)) }
            .clipShape(shape)
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = Space.cardRadius) -> some View { modifier(GlassCard(cornerRadius: cornerRadius)) }
    func field() -> some View {
        padding(.horizontal, Space.tight).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: Space.fieldRadius).fill(.black.opacity(0.2)))
            .overlay(RoundedRectangle(cornerRadius: Space.fieldRadius).strokeBorder(.white.opacity(0.12)))
    }
}

struct AuroraBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.06, blue: 0.16), Color(red: 0.15, green: 0.09, blue: 0.26)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(red: 0.45, green: 0.30, blue: 0.86).opacity(0.5), .clear],
                           center: UnitPoint(x: 0.18, y: -0.05), startRadius: 0, endRadius: 620)
            RadialGradient(colors: [Color(red: 0.78, green: 0.42, blue: 0.96).opacity(0.36), .clear],
                           center: UnitPoint(x: 0.92, y: 0.04), startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

struct PillButtonStyle: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var enabled
    private let shape = RoundedRectangle(cornerRadius: 18)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1).fixedSize()
            .foregroundStyle(.white)
            .padding(.horizontal, Space.card)
            .frame(height: 36)
            .background(shape.fill(filled ? Color.vaultAccentDeep : .white.opacity(0.12)))
            .overlay(shape.strokeBorder(.white.opacity(0.16)))
            .clipShape(shape)
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct IconButtonStyle: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(on ? Color.vaultAccent : .white.opacity(0.85))
            .frame(width: 32, height: 32)
            .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.2 : 0.1)))
            .contentShape(Circle())
    }
}

/// A line of settings: what it is, one sentence, the control at the right.
struct SettingLine<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: Space.section) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            control.accessibilityLabel(title).accessibilityHint(detail)
        }
    }
}

struct Note: View {
    let text: String
    var symbol = "info.circle.fill"
    var color = Color.quiet
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }
            .font(.system(size: 12)).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
