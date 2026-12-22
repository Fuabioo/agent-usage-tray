import AppKit
import Foundation
import Testing
@testable import AgentUsageMenuBar

/// The popover as the owner meets it: hanging from a menu bar item, animated, opened again and again,
/// with a poll changing the rows while it is open.
@MainActor struct RealPopoverTests {
    @Test func contentFillsThePopoverEveryTime() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        let item = NSStatusBar.system.statusItem(withLength: 40)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try #require(item.button)
        button.title = "test"
        try await Task.sleep(nanoseconds: 500_000_000)

        let popover = StatusItemController.makePopover()
        let warning = cli.readings[Sample.codex.id]?.burn
        for opening in 1...4 {
            StatusItemController.show(popover, with: PopoverView(store: store) { _ in }, from: button)
            if opening > 1 {
                cli.readings[Sample.codex.id]?.burn = opening.isMultiple(of: 2) ? nil : warning
                store.refresh()
            }
            try await Task.sleep(nanoseconds: 900_000_000)

            let view = try #require(popover.contentViewController?.view)
            let frame = try #require(view.superview)
            print("GEOMETRY \(opening) content=\(popover.contentSize) view=\(view.frame) safe=\(view.safeAreaRect)",
                  "fitting=\(view.fittingSize) frame=\(frame.bounds)")
            #expect(view.frame.width == PopoverView.width, "opening \(opening)")
            #expect(view.safeAreaRect.size == view.frame.size, "opening \(opening)")
            #expect(abs(view.frame.height - view.fittingSize.height) < 1, "opening \(opening)")
            if let folder = ProcessInfo.processInfo.environment["AGENT_USAGE_SNAPSHOTS"] {
                // From the screen, not from the view: only the window server applies the popover's shape.
                let window = try #require(view.window).windowNumber
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-l\(window)", "\(folder)/real-popover-\(opening).png"]
                try capture.run()
                capture.waitUntilExit()
            }
            popover.close()
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
