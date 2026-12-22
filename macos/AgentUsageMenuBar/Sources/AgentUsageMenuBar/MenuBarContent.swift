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
        var week: Number?
        var near: Number?
        /// Stands where the numbers would be: "–" without a reading, "…" before the first one.
        var placeholder: String?
        var isCached = false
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
        case .live(let reading), .cached(let reading):
            let isCached = row.live == nil
            var account = Account(
                glyph: glyph, pace: reading.tone, isCached: isCached,
                spoken: "\(row.label) \(isCached ? "cached, " : "")\(reading.usedFacts)")
            if mode == .all || (mode == .offPace && reading.isOffPace) {
                account.week = reading.week.map {
                    Number(text: Format.percent($0.usedPct),
                           pace: isCached ? nil : reading.weekIsUsedUp ? .red : reading.today?.pace)
                }
                account.near = reading.near.map {
                    Number(text: Format.percent($0.usedPct), pace: isCached ? nil : $0.pace)
                }
            }
            return account
        }
    }
}

/// Draws `MenuBarContent` into a bitmap.
///
/// The bitmap is baked at once. A `drawingHandler` image is drawn again whenever AppKit likes,
/// sometimes off the main thread, and an empty frame there makes the status item blink out.
enum MenuBarRenderer {
    /// The band the system gives an item's content, on plain and notched displays alike.
    static let height: CGFloat = 22

    private static let weekFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let nearFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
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
        let width: CGFloat
        if let label = content.label {
            let text = text((content.hasWarning ? "⚠\u{FE0E} " : "") + label, Theme.text2, weekFont)
            runs = [.text(text, NSPoint(x: 0, y: (height - text.size().height) / 2))]
            width = text.size().width
        } else {
            width = layOut(content, height: height, into: &runs)
        }
        return bake(runs, size: NSSize(width: max(1, ceil(width)), height: height),
                    appearance: appearance, scale: scale)
    }

    /// Place every account left to right and return the width used.
    ///
    /// The near-term number is tucked under the week, right-aligned to it. Readings are digits and
    /// `%`, which never reach below the baseline, so the two lines can overlap their empty line boxes
    /// and only need `gap` between the ink. That is what allows 12 and 10 pt in a 22 pt band. The two
    /// baselines are the same for every account.
    private static func layOut(_ content: MenuBarContent, height: CGFloat, into runs: inout [Run]) -> CGFloat {
        let columnGap: CGFloat = content.mode == .icons ? 4 : 7
        let gap: CGFloat = 1.75
        let nearInk = inkHeight(nearFont), weekInk = inkHeight(weekFont)
        let weekBaseline = max((height - nearInk - gap - weekInk) / 2, 0) + nearInk + gap
        // `draw(at:)` places the bottom of the line box, which sits a descender below the baseline.
        let weekY = weekBaseline + weekFont.descender
        let nearY = weekBaseline - nearInk - gap + nearFont.descender

        var x: CGFloat = 0
        for (index, account) in content.accounts.enumerated() {
            if index > 0 { x += columnGap }
            if let glyph = AgentAssets.tinted(account.glyph, color: Theme.pace(account.pace), size: glyphSize) {
                runs.append(.image(glyph, NSPoint(x: x, y: (height - glyphSize) / 2)))
            }
            x += glyphSize
            if let placeholder = account.placeholder {
                let text = text(placeholder, Theme.text2, weekFont)
                runs.append(.text(text, NSPoint(x: x + numberGap, y: (height - text.size().height) / 2)))
                x += numberGap + text.size().width
            }
            if let week = account.week {
                let weekText = text(week.text, Theme.pace(week.pace), weekFont)
                let start = x + numberGap
                var end = start + weekText.size().width
                if let near = account.near {
                    let nearText = text(near.text, Theme.pace(near.pace), nearFont)
                    // A near-term number wider than the week grows to the right, never over the glyph.
                    let nearX = max(start, end - nearText.size().width)
                    runs.append(.text(weekText, NSPoint(x: start, y: weekY)))
                    runs.append(.text(nearText, NSPoint(x: nearX, y: nearY)))
                    end = max(end, nearX + nearText.size().width)
                } else {
                    runs.append(.text(weekText, NSPoint(x: start, y: (height - weekText.size().height) / 2)))
                }
                x = end
            }
            if account.isCached {
                runs.append(.clock(NSPoint(x: x + clockGap, y: height - 2 - clockSize)))
                x += clockGap + clockSize
            }
        }
        return x
    }

    private static func text(_ string: String, _ color: NSColor, _ font: NSFont) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.foregroundColor: color, .font: font])
    }

    /// Height of the drawn digits and `%`, which overshoots the cap height.
    private static func inkHeight(_ font: NSFont) -> CGFloat {
        text("0%", .black, font).boundingRect(
            with: CGSize(width: 1_000, height: 1_000),
            options: [.usesLineFragmentOrigin, .usesDeviceMetrics]).height
    }

    /// The mark that says "this is an old reading": a small clock in the text color.
    private static func drawClock(at origin: NSPoint) {
        Theme.text.setStroke()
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
