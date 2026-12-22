import AppKit
import SwiftUI

/// What the menu bar item says, before it is drawn. Equatable, so an unchanged item is not baked
/// again on every tick.
struct MenuBarContent: Equatable {
    struct Number: Equatable {
        var text: String
        var pace: PaceColor?
    }

    struct Account: Equatable {
        var glyph: AgentGlyph
        /// Color of the glyph; nil is neutral.
        var pace: PaceColor?
        /// Today's headroom, the figure of the account's popover row: "28%" left, "−5%" over.
        var number: Number?
        /// Stands where the number would be: "–" without a reading, "…" before the first one.
        var placeholder: String?
        /// An old reading has no headroom to show, so a clock mark stands for it.
        var isStale = false
        var spoken: String
    }

    var accounts: [Account]
    var mode: MenuBarMode
    /// Replaces the accounts when there is none to draw.
    var label: String?
    var hasWarning = false

    init(rows: [AccountRow], mode: MenuBarMode, isBlocked: Bool = false) {
        self.mode = mode
        hasWarning = isBlocked
        accounts = isBlocked ? [] : rows.map { Self.account($0, mode: mode) }
        // Before anything is read one ellipsis speaks for the whole item.
        if accounts.count > 1, rows.allSatisfy({ $0.state == .loading }) {
            for index in accounts.indices.dropLast() { accounts[index].placeholder = nil }
        }
        label = accounts.isEmpty ? "Agent Usage" : nil
    }

    var spoken: String {
        if hasWarning { return "Agent Usage, needs attention" }
        return (["Agent Usage"] + accounts.map(\.spoken)).joined(separator: ", ")
    }

    private static func account(_ row: AccountRow, mode: MenuBarMode) -> Account {
        let glyph = row.account.glyph
        switch row.state {
        case .loading:
            return Account(glyph: glyph, placeholder: "…", spoken: "\(row.label) loading")
        case .signedOut:
            return Account(glyph: glyph, placeholder: "–", spoken: "\(row.label) signed out")
        case .failed:
            return Account(glyph: glyph, placeholder: "–", spoken: "\(row.label) no reading")
        case .cached:
            return Account(glyph: glyph, isStale: true, spoken: "\(row.label) stale")
        case .live(let reading):
            let usedUp = reading.weekIsUsedUp || reading.sessionIsUsedUp
            var account = Account(
                glyph: glyph, pace: reading.tone,
                spoken: "\(row.label) \(usedUp ? "0% left, " : "")\(RowVerdict(row).spoken)")
            if mode == .all || (mode == .offPace && reading.isOffPace) {
                account.number = headroom(reading)
                account.placeholder = account.number == nil ? "–" : nil
            }
            return account
        }
    }

    /// A used-up week or 5h limit leaves nothing, whatever today's share says. Over pace carries a
    /// minus sign, so it reads without its color.
    private static func headroom(_ reading: Reading) -> Number? {
        if reading.weekIsUsedUp || reading.sessionIsUsedUp { return Number(text: "0%", pace: .red) }
        guard let left = reading.today?.leftPct else { return nil }
        let points = Int(abs(left).rounded())
        return Number(text: left < 0 && points > 0 ? "\u{2212}\(points)%" : "\(points)%", pace: reading.tone)
    }
}

/// Draws `MenuBarContent` into a bitmap.
///
/// The bitmap is baked at once. A `drawingHandler` image is drawn again whenever AppKit likes,
/// sometimes off the main thread, and an empty frame there makes the status item blink out.
enum MenuBarRenderer {
    /// The band the system gives an item's content, on plain and notched displays alike.
    static let height: CGFloat = 22

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let glyphSize: CGFloat = 16
    private static let numberGap: CGFloat = 4
    private static let clockGap: CGFloat = 2
    private static let clockSize: CGFloat = 10

    private enum Run {
        case text(NSAttributedString, NSPoint)
        case image(NSImage, NSPoint)
        case clock(NSPoint)
    }

    static func image(
        _ content: MenuBarContent, appearance: NSAppearance, height: CGFloat = height, scale: CGFloat? = nil
    ) -> NSImage {
        var runs: [Run] = []
        var x: CGFloat = 0
        /// Sets one line of text at `x`, centered in the band.
        func place(_ string: String, _ color: NSColor) {
            let line = text(string, color, font)
            runs.append(.text(line, NSPoint(x: x, y: (height - line.size().height) / 2)))
            x += line.size().width
        }
        if let label = content.label {
            place((content.hasWarning ? "⚠\u{FE0E} " : "") + label, Theme.text2)
        } else {
            // Every account is a glyph, then at most one thing after it: a number, a placeholder or
            // the clock mark of an old reading.
            for (index, account) in content.accounts.enumerated() {
                if index > 0 { x += content.mode == .icons ? 4 : 7 }
                if let glyph = AgentAssets.tinted(account.glyph, color: Theme.pace(account.pace), size: glyphSize) {
                    runs.append(.image(glyph, NSPoint(x: x, y: (height - glyphSize) / 2)))
                }
                x += glyphSize
                if let number = account.number {
                    x += numberGap
                    place(number.text, Theme.pace(number.pace))
                } else if let placeholder = account.placeholder {
                    x += numberGap
                    place(placeholder, Theme.text2)
                }
                if account.isStale {
                    runs.append(.clock(NSPoint(x: x + clockGap, y: (height - clockSize) / 2)))
                    x += clockGap + clockSize
                }
            }
        }
        return bake(runs, size: NSSize(width: max(1, ceil(x)), height: height),
                    appearance: appearance, scale: scale)
    }

    private static func text(_ string: String, _ color: NSColor, _ font: NSFont) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.foregroundColor: color, .font: font])
    }

    /// The mark that says "this is an old reading": a small clock, as muted as the glyph beside it.
    private static func drawClock(at origin: NSPoint) {
        Theme.pace(nil).setStroke()
        let circle = NSBezierPath(ovalIn: NSRect(x: origin.x + 1, y: origin.y + 1, width: 8, height: 8))
        circle.lineWidth = 1.1
        circle.stroke()
        let hands = NSBezierPath()
        hands.move(to: NSPoint(x: origin.x + 5, y: origin.y + 7.1))
        hands.line(to: NSPoint(x: origin.x + 5, y: origin.y + 5))
        hands.line(to: NSPoint(x: origin.x + 6.5, y: origin.y + 4.1))
        hands.lineWidth = 1.1
        hands.lineCapStyle = .round
        hands.stroke()
    }

    private static func bake(
        _ runs: [Run], size: NSSize, appearance: NSAppearance, scale: CGFloat?
    ) -> NSImage {
        let scale = scale ?? max(NSScreen.screens.map(\.backingScaleFactor).max() ?? 2, 2)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)),
            pixelsHigh: Int(ceil(size.height * scale)), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return NSImage(size: size) }
        // The context takes its points-to-pixels scale from this size, so it has to be set first.
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return NSImage(size: size) }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            for run in runs {
                switch run {
                case .text(let text, let point): text.draw(at: point)
                case .image(let image, let point): image.draw(at: point, from: .zero, operation: .sourceOver, fraction: 1)
                case .clock(let point): drawClock(at: point)
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        image.isTemplate = false
        return image
    }
}

/// The item as Settings previews it, in the window's own appearance.
struct MenuBarPreview: View {
    let content: MenuBarContent
    var scale: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua) ?? .currentDrawing()
        let image = MenuBarRenderer.image(content, appearance: appearance, scale: 3)
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: image.size.width * scale, height: image.size.height * scale)
            .accessibilityLabel(content.spoken)
    }
}
