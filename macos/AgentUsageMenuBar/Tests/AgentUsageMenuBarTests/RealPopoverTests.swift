import AppKit
import Foundation
import Testing
@testable import AgentUsageMenuBar

/// The popover as the owner meets it: hanging from a menu bar item, animated, opened again and again,
/// with a poll changing the rows while it is open.
@MainActor @Suite(.serialized) struct RealPopoverTests {
    init() { prepareForDrawing() }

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
            try capture(try #require(view.window), as: "screen-popover-\(opening)")
            popover.close()
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// With `AGENT_USAGE_SNAPSHOTS` set: the states of the popover and Settings as the screen shows them.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AGENT_USAGE_SNAPSHOTS"] != nil),
          arguments: [NSAppearance.Name.aqua, .darkAqua])
    func onScreen(_ name: NSAppearance.Name) async throws {
        let suffix = name == .aqua ? "light" : "dark"
        let store = try await loadedStore(Sample.normal())
        let item = NSStatusBar.system.statusItem(withLength: 40)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try #require(item.button)
        try await Task.sleep(nanoseconds: 400_000_000)
        let popover = StatusItemController.makePopover()
        popover.appearance = NSAppearance(named: name)
        for (state, opened) in [("closed", nil), ("open", PopoverView.Opened.row(Sample.codex.id))] {
            StatusItemController.show(popover, with: PopoverView(store: store, opened: opened) { _ in }, from: button)
            try await Task.sleep(nanoseconds: 700_000_000)
            try capture(try #require(popover.contentViewController?.view.window), as: "screen-popover-\(state)-\(suffix)")
            popover.close()
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        let link = CommandLinkModel(link: CommandLink(bundledCLI: URL(fileURLWithPath: "/bin/ls"),
                                                          home: FileManager.default.temporaryDirectory,
                                                          defaults: temporaryDefaults()), path: { [] })
        let settings = SettingsWindowController(
            store: store, settings: store.settings,
            loginItem: LoginItem(read: { .enabled }, write: { _ in }), commandLink: link)
        settings.window.appearance = NSAppearance(named: name)
        settings.window.orderFrontRegardless()
        for (pane, destination) in [("general", SettingsDestination.general),
                                    ("accounts", .accounts(Sample.personal.id)), ("menu-bar", .menuBar)] {
            settings.select(destination)
            try await Task.sleep(nanoseconds: 500_000_000)
            try capture(settings.window, as: "screen-settings-\(pane)-\(suffix)")
        }
        settings.window.close()
    }

    /// From the screen, not from the view: only the window server applies the window's shape.
    private func capture(_ window: NSWindow, as name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["AGENT_USAGE_SNAPSHOTS"] else { return }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l\(window.windowNumber)", "\(folder)/\(name).png"]
        try capture.run()
        capture.waitUntilExit()
    }
}
