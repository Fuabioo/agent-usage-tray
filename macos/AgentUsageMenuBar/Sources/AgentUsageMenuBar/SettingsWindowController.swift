import AppKit
import Combine
import SwiftUI

/// Where a link into Settings leads.
enum SettingsDestination: Equatable {
    case lastPane
    case general
    /// The Accounts pane, with this account selected.
    case accounts(String?)
    case menuBar
}

enum SettingsPane: Int, CaseIterable {
    case general, accounts, menuBar

    var title: String {
        switch self {
        case .general: return "General"
        case .accounts: return "Accounts"
        case .menuBar: return "Menu bar"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .accounts: return "person"
        case .menuBar: return "menubar.rectangle"
        }
    }
}

/// Selection shared by the window and its Accounts pane.
final class SettingsNavigation: ObservableObject {
    @Published var selectedAccount: String?
}

/// The Settings window: three toolbar tabs of one fixed size.
final class SettingsWindowController {
    static let paneSize = NSSize(width: 560, height: 326)

    private let store: UsageStore
    private let settings: AppSettings
    private let loginItem: LoginItem
    private let commandLink: CommandLinkModel
    let navigation = SettingsNavigation()
    private(set) lazy var tabs = makeTabs()
    private(set) lazy var window = makeWindow()

    init(store: UsageStore, settings: AppSettings, loginItem: LoginItem, commandLink: CommandLinkModel) {
        self.store = store
        self.settings = settings
        self.loginItem = loginItem
        self.commandLink = commandLink
    }

    func show(_ destination: SettingsDestination) {
        select(destination)
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func select(_ destination: SettingsDestination) {
        _ = window
        switch destination {
        case .lastPane: break
        case .general: tabs.selectedTabViewItemIndex = SettingsPane.general.rawValue
        case .menuBar: tabs.selectedTabViewItemIndex = SettingsPane.menuBar.rawValue
        case .accounts(let id):
            if let id { navigation.selectedAccount = id }
            tabs.selectedTabViewItemIndex = SettingsPane.accounts.rawValue
        }
    }

    private func makeTabs() -> NSTabViewController {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        for pane in SettingsPane.allCases {
            let host = NSHostingController(rootView: SettingsPaneFrame(store: store, settings: settings) {
                self.content(of: pane)
            })
            host.sizingOptions = []
            host.preferredContentSize = Self.paneSize
            host.title = pane.title
            let item = NSTabViewItem(viewController: host)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        tabs.selectedTabViewItemIndex = SettingsPane.accounts.rawValue
        return tabs
    }

    @ViewBuilder private func content(of pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            ScrollIfNeeded(margin: 16) {
                GeneralPane(store: self.store, loginItem: self.loginItem, commandLink: self.commandLink)
            }
        case .accounts:
            AccountsPane(store: store, settings: settings, navigation: navigation)
        case .menuBar:
            ScrollIfNeeded(margin: 16) { MenuBarPane(store: self.store, settings: self.settings) }
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.setContentSize(Self.paneSize)
        return window
    }
}
