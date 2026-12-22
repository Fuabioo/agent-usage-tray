import AppKit
import SwiftUI

/// Which artwork an account is drawn with. The login in an agent's own folder gets the plain mark; a
/// second Claude Code login gets the circled variant, so the two never look the same.
struct AgentGlyph: Equatable, Hashable {
    let asset: String

    init(agent: String, dir: String?) {
        let isSecondClaude = agent == "claude" && !AccountIdentity.isDefaultFolder(agent: agent, dir: dir)
        asset = isSecondClaude ? "claude-alt" : agent
    }

    /// The SF Symbol used when no logo is bundled.
    var fallbackSymbol: String {
        switch asset {
        case "claude": return "sparkle"
        case "claude-alt": return "sparkles"
        case "codex": return "chevron.left.forwardslash.chevron.right"
        default: return "cpu"
        }
    }
}

/// Loads the bundled `<asset>.pdf` logos and tints them. The PDFs are vector, so a glyph stays crisp
/// at any size.
enum AgentAssets {
    /// Folder holding the logo PDFs. Tests point it at the source tree, since they run unbundled.
    static var directory: URL? = Bundle.main.resourceURL

    private static var cache: [String: NSImage] = [:]

    static func tinted(_ glyph: AgentGlyph, color: NSColor, size: CGFloat) -> NSImage? {
        guard let base = logo(glyph) ?? symbol(glyph, size: size) else { return nil }
        let scale = size / max(base.size.width, base.size.height, 1)
        let drawn = NSSize(width: base.size.width * scale, height: base.size.height * scale)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            base.draw(in: NSRect(
                x: (rect.width - drawn.width) / 2, y: (rect.height - drawn.height) / 2,
                width: drawn.width, height: drawn.height))
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func logo(_ glyph: AgentGlyph) -> NSImage? {
        if let cached = cache[glyph.asset] { return cached }
        guard let url = directory?.appendingPathComponent("\(glyph.asset).pdf"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = false
        cache[glyph.asset] = image
        return image
    }

    private static func symbol(_ glyph: AgentGlyph, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: glyph.fallbackSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }
}

/// An account glyph in SwiftUI, drawn through the same path as the menu bar.
struct AgentGlyphView: View {
    let glyph: AgentGlyph
    let color: NSColor
    var size: CGFloat = 16
    /// Read so the glyph is tinted again when the appearance flips.
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = AgentAssets.tinted(glyph, color: color, size: size) {
            Image(nsImage: image)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}
