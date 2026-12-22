import AppKit
import Combine
import SwiftUI

/// Owns the menu bar item: draws it, opens the popover on a left click and the menu on a right click.
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = StatusItemController.makePopover()
    private let store: UsageStore
    private let settings: AppSettings
    private let loginItem: LoginItem
    private let settingsWindow: SettingsWindowController
    private var cancellables = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    /// What the item was last drawn from. Replacing the button's image fires the appearance
    /// observation again, so drawing only on a real difference is also what stops a redraw loop.
    private var drawn: (content: MenuBarContent, appearance: NSAppearance.Name)?

    init(store: UsageStore, settings: AppSettings, loginItem: LoginItem,
         settingsWindow: SettingsWindowController) {
        self.store = store
        self.settings = settings
        self.loginItem = loginItem
        self.settingsWindow = settingsWindow
        super.init()

        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // Only a hint: the value it carries is the app's appearance, not the button's own.
            appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { self?.draw() }
            }
        }
        // `objectWillChange` fires before the change lands; the next run-loop turn reads the new value.
        store.objectWillChange.merge(with: settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.draw() }
            .store(in: &cancellables)
        draw()
    }

    private func draw() {
        guard let button = statusItem.button else { return }
        let content = MenuBarContent(rows: store.menuBarRows, mode: settings.menuBarMode,
                                     isBlocked: store.blockingError != nil)
        let appearance = button.effectiveAppearance
        if let drawn, drawn == (content, appearance.name) { return }
        drawn = (content, appearance.name)
        let band = button.bounds.height > 0 ? button.bounds.height : MenuBarRenderer.height
        button.image = MenuBarRenderer.image(content, appearance: appearance, height: band)
        button.setAccessibilityLabel(content.spoken)
    }

    // MARK: - Clicks

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover(from: sender)
        }
    }

    private func showPopover(from button: NSStatusBarButton) {
        store.refreshIfOld()
        // A new view each time, so the popover opens with its rows closed.
        let view = PopoverView(store: store) { [weak self] destination in self?.openSettings(destination) }
        // The menu bar's own appearance follows the wallpaper; the popover follows the system.
        popover.appearance = NSApp.effectiveAppearance
        Self.show(popover, with: view, from: button)
    }

    static func show(_ popover: NSPopover, with view: PopoverView, from button: NSView) {
        fill(popover, with: view)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard let content = popover.contentViewController?.view else { return }
        content.window?.makeKey()
        colorArrow(around: content)
    }

    /// Paint the frame around the content, arrow included, in the content's own color. The content
    /// itself stays inside the frame: `hasFullSizeContent` would add safe-area margins to its size,
    /// and the two then resize each other while the popover is open.
    private static func colorArrow(around content: NSView) {
        guard let frame = content.superview, !frame.subviews.contains(where: { $0 is SurfaceView }) else { return }
        let surface = SurfaceView(frame: frame.bounds)
        surface.autoresizingMask = [.width, .height]
        frame.addSubview(surface, positioned: .below, relativeTo: content)
    }

    private final class SurfaceView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            Theme.surface.setFill()
            dirtyRect.fill()
        }
    }

    static func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        return popover
    }

    /// The popover follows the view's size, which changes as rows open and close.
    static func fill(_ popover: NSPopover, with view: PopoverView) {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.contentSize = host.view.fittingSize
    }

    private func openSettings(_ destination: SettingsDestination) {
        if popover.isShown { popover.performClose(nil) }
        settingsWindow.show(destination)
    }

    // MARK: - Menu

    private func showMenu() {
        loginItem.reload()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let refresh = menu.addItem(withTitle: "Refresh", action: #selector(refreshAll), keyEquivalent: "r")
        refresh.isEnabled = !store.isPolling
        menu.addItem(withTitle: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        let launch = menu.addItem(
            withTitle: "Launch at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        launch.state = loginItem.isEnabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refreshAll() { store.refresh(fresh: true) }
    @objc private func openSettingsFromMenu() { openSettings(.lastPane) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleLoginItem() {
        loginItem.setEnabled(!loginItem.isEnabled)
        // A refusal is explained in Settings, where the same switch lives.
        if loginItem.problem != nil { openSettings(.general) }
    }
}
