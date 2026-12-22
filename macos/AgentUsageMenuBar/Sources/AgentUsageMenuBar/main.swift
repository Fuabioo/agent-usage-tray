import AppKit

/// Starts the menu bar app. `LSUIElement` in Info.plist keeps it out of the Dock; `.accessory` does
/// the same when the binary runs outside a bundle.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppSettings()
        let store = UsageStore(settings: settings, cli: ProcessCLI())
        let loginItem = LoginItem.system()
        let commandLink = CommandLinkModel(link: CommandLink(defaults: settings.defaults))
        statusItem = StatusItemController(
            store: store, settings: settings, loginItem: loginItem,
            settingsWindow: SettingsWindowController(
                store: store, settings: settings, loginItem: loginItem, commandLink: commandLink))
        store.start()
    }
}

/// A menu bar app shows no main menu, but text fields and windows still take ⌘C, ⌘V and ⌘W from it.
func editingMenu() -> NSMenu {
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let item = NSMenuItem()
    item.submenu = edit
    let main = NSMenu()
    main.addItem(NSMenuItem())
    main.addItem(item)
    return main
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.mainMenu = editingMenu()
app.run()
