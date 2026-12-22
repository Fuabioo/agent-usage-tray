import AppKit
import SwiftUI

/// The design tokens of `design/tokens.css`, resolved per appearance.
enum Theme {
    static let surface = dynamic(0xFFFFFF, 0x171A1D)
    static let surfaceSubtle = dynamic(0xF7F8FA, 0x1F2226)
    static let control = dynamic(0x000000, 0xFFFFFF, alpha: 0.06, 0.09)
    static let controlHover = dynamic(0x000000, 0xFFFFFF, alpha: 0.10, 0.14)
    static let stroke = dynamic(0x000000, 0xFFFFFF, alpha: 0.14, 0.16)
    static let strokeSubtle = dynamic(0x000000, 0xFFFFFF, alpha: 0.07, 0.09)
    static let track = dynamic(0x000000, 0xFFFFFF, alpha: 0.10, 0.13)

    static let text = dynamic(0x0E0F13, 0xF9FAFC)
    static let text2 = dynamic(0x4C5057, 0xAAAEB4)
    static let text3 = dynamic(0x5F636A, 0x94989F)

    static let accent = dynamic(0x4E56D3, 0x5761D8)
    static let accentText = dynamic(0x494FCC, 0xA9B8FF)

    static let terminal = dynamic(0x0E0F13, 0x0E0F13)
    static let terminalText = dynamic(0xF0F2F4, 0xF0F2F4)
    static let terminalDim = dynamic(0x94989F, 0x94989F)

    static let desktop = dynamic(0xAEB6D8, 0x262C47)
    static let menuBar = dynamic(0xFFFFFF, 0x000000, alpha: 0.55, 0.40)

    static let surplus = dynamic(0x00675E, 0x72E5D0)
    static let green = dynamic(0x006B2D, 0x75DF8F)
    static let yellow = dynamic(0x7B5100, 0xF8C655)
    static let red = dynamic(0xB71824, 0xFF847D)

    /// The color of a live pace verdict; nil, meaning no live verdict, is neutral.
    static func pace(_ pace: PaceColor?) -> NSColor {
        switch pace {
        case .surplus: return surplus
        case .green: return green
        case .yellow: return yellow
        case .red: return red
        case nil: return text2
        }
    }

    static let caption = Font.system(size: 11)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let body = Font.system(size: 13)
    static let title = Font.system(size: 15, weight: .semibold)

    private static func dynamic(
        _ light: UInt32, _ dark: UInt32, alpha lightAlpha: CGFloat = 1, _ darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [
                .aqua, .darkAqua, .vibrantLight, .vibrantDark,
            ]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        }
    }
}

extension Color {
    init(_ token: NSColor, opacity: Double) { self = Color(nsColor: token).opacity(opacity) }
}

extension ShapeStyle where Self == Color {
    static func token(_ color: NSColor) -> Color { Color(nsColor: color) }
}

/// The small filled button of the popover and the banners.
struct MiniButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.token(Theme.text))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                .token(hovering || configuration.isPressed ? Theme.controlHover : Theme.control),
                in: RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
    }
}

/// The white (or near-black) panel Settings groups its rows in.
struct Panel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.token(Theme.surface), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.token(Theme.strokeSubtle)))
    }
}

extension View {
    func panel() -> some View { modifier(Panel()) }
}
