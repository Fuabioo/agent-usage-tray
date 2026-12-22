import AppKit
import SwiftUI
import Testing
@testable import AgentUsageMenuBar

/// Draws the real views in every state. With `AGENT_USAGE_SNAPSHOTS` set to a folder the pictures are
/// kept there as `<state>-<light|dark>.png`; otherwise only that they draw is checked.
@MainActor @Suite(.serialized) struct SnapshotTests {
    private let folder = ProcessInfo.processInfo.environment["AGENT_USAGE_SNAPSHOTS"]

    init() { prepareForDrawing() }

    private func save(_ view: NSView, as name: String) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        guard let folder else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    /// Host a view in a window that is never ordered in, in both appearances.
    private func snapshot(_ name: String, background: NSColor = Theme.surface, _ view: some View) async throws {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.backgroundColor = background
            window.contentView = host
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 80_000_000)
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try save(host, as: "\(name)-\(suffix)")
        }
    }

    private func popover(_ name: String, _ cli: StubCLI, opened: PopoverView.Opened? = nil) async throws {
        let store = try await loadedStore(cli)
        try await snapshot("popover-\(name)", PopoverView(store: store, opened: opened) { _ in })
    }

    @Test func popoverStates() async throws {
        try await popover("normal", Sample.normal())
        try await popover("open", Sample.normal(), opened: .row(Sample.claude.id))
        try await popover("open-cached", Sample.normal(), opened: .row(Sample.personal.id))
        try await popover("six", Sample.six())
        try await popover("one", Sample.cli([(Sample.claude, Sample.claudeLive)]))
        try await popover("cached", Sample.cli([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexFine),
            (Sample.personal, Sample.personalCached)]))
        try await popover("signed-out", Sample.cli([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexOver),
            (Sample.personal, Sample.personalSignedOut)]))
        try await popover("rate-limited", Sample.cli([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexLimited),
            (Sample.personal, Sample.personalCached)]))
        try await popover("slow-down", Sample.cli([
            (Sample.codex, Sample.codexOver),
            (Sample.personal, Sample.live(.out, left: 53, .surplus, used: 22, resets: 89.8,
                                          near: Sample.session(100, .red)))]))
        try await popover("no-accounts", StubCLI([]))

        // Long labels, an old reading without a time, and every kind of warning line.
        var untimed = Sample.personalCached
        untimed.readAt = nil
        let long = Sample.cli([
            (TrackedAccount(name: "acme", agent: "claude", dir: "~/.claude-acme",
                            label: "Acme Corporation client workspace"), Sample.codexOver),
            (TrackedAccount(name: "studio", agent: "codex", dir: "~/.codex-studio",
                            label: "Design studio shared Codex seat"), untimed),
            (Sample.work, Sample.live(.tight, left: 40, .green, used: 35, resets: 80,
                                      near: Sample.session(85, .red))),
            (Sample.codex, Sample.live(.tight, left: 24, .green, used: 26, day: 2, resets: 100,
                                       near: Sample.last5h(26, .red), burn: .init(pctPerDay: 31))),
            (Sample.client, Sample.live(.out, left: -25, .red, used: 100, resets: 30, near: Sample.last5h(9))),
        ])
        try await popover("long", long)
        try await popover("long-open", long, opened: .row(Sample.codex.id))

        let broken = Sample.normal()
        broken.configError = CLIError(kind: .config, message: "unknown key \"colour\"",
                                      path: "~/.config/agent-usage/config.json", line: 12)
        try await popover("config-error", broken)

        let failing = Sample.normal()
        failing.usageError = CLIError(kind: .failed, message: "The usage check took too long.")
        try await popover("failed", failing)
    }

    /// The view keeps its size inside a real popover, whose arrow the surface has to fill.
    @Test func popoverInItsWindow() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        let anchor = NSWindow(contentRect: NSRect(x: 300, y: 600, width: 60, height: 22),
                              styleMask: .borderless, backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.alphaValue = 0
        anchor.orderBack(nil)
        let popover = StatusItemController.makePopover()
        popover.animates = false
        StatusItemController.fill(popover, with: PopoverView(store: store) { _ in })
        popover.show(relativeTo: .zero, of: try #require(anchor.contentView), preferredEdge: .minY)
        try await Task.sleep(nanoseconds: 300_000_000)
        let view = try #require(popover.contentViewController?.view)
        #expect(view.frame.width == PopoverView.width)
        let height = view.frame.height
        #expect(height > 290 && height < 330)
        try save(try #require(view.window?.contentView?.superview ?? view.window?.contentView), as: "popover-window")

        // Codex loses its warning line, and the popover gets shorter by it.
        cli.readings[Sample.codex.id]?.burn = nil
        store.refresh()
        try await wait { !store.isPolling }
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(view.frame.height < height)
        popover.close()
        anchor.orderOut(nil)
    }

    /// The first poll is held open while the picture is taken.
    @Test func popoverWhileLoading() async throws {
        let cli = Sample.normal()
        let gate = DispatchSemaphore(value: 0)
        cli.duringUsage = { gate.wait() }
        let store = UsageStore(settings: temporarySettings(), cli: cli, clock: { fixedNow })
        store.refresh()
        try await wait { store.config != nil }
        try await snapshot("popover-loading", PopoverView(store: store) { _ in })
        try menuBar("loading", MenuBarContent(rows: store.menuBarRows, mode: .all))
        gate.signal()
        try await wait { !store.isPolling }
    }

    private func menuBar(_ name: String, _ content: MenuBarContent) throws {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let appearance = try #require(NSAppearance(named: appearance))
            let image = MenuBarRenderer.image(content, appearance: appearance, scale: 4)
            let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
            #expect(image.size.height == MenuBarRenderer.height)
            // Ink must reach the right half: a bitmap drawn at the wrong scale leaves it empty.
            let inked = (bitmap.pixelsWide / 2..<bitmap.pixelsWide).contains { x in
                (0..<bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.5 }
            }
            #expect(inked)
            guard let folder else { continue }
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let canvas = NSImage(size: NSSize(width: bitmap.pixelsWide + 40, height: bitmap.pixelsHigh))
            canvas.lockFocus()
            appearance.performAsCurrentDrawingAppearance {
                Theme.desktop.setFill()
                NSRect(origin: .zero, size: canvas.size).fill()
                image.draw(in: NSRect(x: 20, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
            }
            canvas.unlockFocus()
            let flattened = try #require(canvas.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(flattened.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("menubar-\(name)-\(suffix).png"))
        }
    }

    @Test func menuBarStates() async throws {
        let rows = try await loadedStore(Sample.normal()).rows
        for mode in MenuBarMode.allCases {
            try menuBar(mode.rawValue, MenuBarContent(rows: rows, mode: mode))
        }
        let six = try await loadedStore(Sample.six()).rows
        try menuBar("six", MenuBarContent(rows: six, mode: .all))
        let signedOut = try await loadedStore(Sample.cli([
            (Sample.claude, Sample.claudeLive), (Sample.personal, Sample.personalSignedOut)])).rows
        try menuBar("signed-out", MenuBarContent(rows: signedOut, mode: .all))
        let usedUp = try await loadedStore(Sample.cli([
            (Sample.claude, Sample.live(.out, left: -25, .red, used: 100, resets: 30, near: Sample.last5h(9))),
            (Sample.work, Sample.live(.tight, left: 8, .yellow, used: 67, resets: 44.8, near: Sample.session(38))),
            (Sample.codex, Sample.codexLimited)])).rows
        try menuBar("used-up", MenuBarContent(rows: usedUp, mode: .all))
        try menuBar("empty", MenuBarContent(rows: [], mode: .all))
        try menuBar("error", MenuBarContent(rows: [], mode: .all, isBlocked: true))
    }

    // MARK: - Settings

    private func settingsWindow(_ store: UsageStore, linked: Bool = true) async throws -> SettingsWindowController {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cli = home.appendingPathComponent("App.app/Contents/MacOS/agent-usage")
        try FileManager.default.createDirectory(
            at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let link = CommandLink(bundledCLI: cli, home: home, defaults: store.settings.defaults)
        if linked { try link.install() }
        let folder = link.ownLink.deletingLastPathComponent().path
        let model = CommandLinkModel(link: link, path: { [folder] })
        return SettingsWindowController(
            store: store, settings: store.settings,
            loginItem: LoginItem(read: { .enabled }, write: { _ in }), commandLink: model)
    }

    private func settings(
        _ name: String, _ store: UsageStore, _ destination: SettingsDestination, linked: Bool = true
    ) async throws {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let controller = try await settingsWindow(store, linked: linked)
            controller.window.appearance = NSAppearance(named: appearance)
            controller.select(destination)
            controller.window.layoutIfNeeded()
            // Off every screen: SwiftUI only builds its lists and runs `onAppear` in a window that is in.
            controller.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            controller.window.orderBack(nil)
            try await Task.sleep(nanoseconds: 700_000_000)
            #expect(controller.window.title != "")
            try save(try #require(controller.window.contentView?.superview), as: "settings-\(name)-\(suffix)")
            controller.window.orderOut(nil)
        }
    }

    @Test func settingsPanes() async throws {
        let store = try await loadedStore(Sample.normal())
        try await settings("accounts", store, .accounts(Sample.personal.id))
        try await settings("general", store, .general)
        try await settings("general-unlinked", store, .general, linked: false)
        try await settings("menu-bar", store, .menuBar)

        let signedOut = try await loadedStore(Sample.cli([
            (Sample.claude, Sample.claudeLive), (Sample.personal, Sample.personalSignedOut)]))
        try await settings("signed-out", signedOut, .accounts(Sample.personal.id))
        try await settings("empty", try await loadedStore(StubCLI([])), .accounts(nil))

        let broken = Sample.normal()
        let store2 = try await loadedStore(broken)
        broken.configError = CLIError(kind: .config, message: "unknown key \"colour\"",
                                      path: "~/.config/agent-usage/config.json", line: 12)
        store2.refresh()
        try await wait { !store2.isPolling }
        try await settings("config-error", store2, .accounts(nil))

        let noticed = try await loadedStore(Sample.normal())
        noticed.settings.addNotice(Notice.text(
            "Work was not imported",
            because: "It uses a login this version cannot read. Sign in again from ~/.claude-work, "
                + "then add it in Accounts."))
        try await settings("notice", noticed, .menuBar)
        try await settings("notice-general", noticed, .general)
        noticed.settings.addNotice(Notice.text("Client could not be imported", because: "\"client\" is a command."))
        try await settings("notices", noticed, .menuBar)
    }

    @Test func settingsSheets() async throws {
        let store = try await loadedStore(Sample.normal())
        let found = [
            FoundLogin(agent: "claude", dir: "~/.claude-personal", name: "personal", signedIn: true),
            FoundLogin(agent: "claude", dir: "~/.claude-work", name: "work", signedIn: true),
        ].map(AddAccountSheet.Candidate.init)
        let background = NSColor.windowBackgroundColor
        try await snapshot("sheet-add", background: background,
                           AddAccountSheet(store: store, search: .done(found)) { _ in })
        try await snapshot("sheet-add-none", background: background,
                           AddAccountSheet(store: store, search: .done([])) { _ in })
        try await snapshot("sheet-add-folder", background: background,
                           AddAccountSheet(store: store, search: .done([.init(folder: "/clients/acme/.claude")])) { _ in })
        try await snapshot("sheet-add-duplicate", background: background,
                           AddAccountSheet(store: store, search: .done(found),
                                           problem: "\"personal\" is already the name of ~/.claude-personal.") { _ in })
        try await snapshot("sheet-stop", background: background,
                           StopTrackingSheet(store: store, account: Sample.personal))
    }
}
