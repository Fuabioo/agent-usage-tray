import Combine
import Foundation

/// What the menu bar item shows.
enum MenuBarMode: String, CaseIterable, Identifiable {
    case all
    case offPace = "off-pace"
    case icons

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Every account"
        case .offPace: return "Off pace only"
        case .icons: return "Icons only"
        }
    }

    var detail: String {
        switch self {
        case .all: return "An icon and the percent left today, for each account."
        case .offPace: return "Every icon. A number only when an account is running low."
        case .icons: return "Colored icons without numbers. Takes the least room."
        }
    }

    /// Reads a stored value, including the seven that version 0.1 wrote. Its `selectedAgent` also
    /// hides the other accounts; `LegacyImport` does that part.
    init(stored: String?) {
        switch stored {
        case "iconOnly": self = .icons
        case "worstMetric", "iconWorst", "onlyAttention": self = .offPace
        case "perAgentPercent", "perAgentBoth", "selectedAgent": self = .all
        default: self = stored.flatMap(MenuBarMode.init(rawValue:)) ?? .all
        }
    }
}

/// The preferences that belong to the app alone. Accounts, their order and the work days live in the
/// CLI's config file, never here.
final class AppSettings: ObservableObject {
    enum Key {
        static let menuBarMode = "menuBarMode"
        static let hiddenAccounts = "hiddenAccounts"
        static let notices = "notices"
        static let commandLinkTarget = "commandLinkTarget"
    }

    let defaults: UserDefaults

    @Published var menuBarMode: MenuBarMode {
        didSet { defaults.set(menuBarMode.rawValue, forKey: Key.menuBarMode) }
    }

    /// Accounts left out of the menu bar, by `TrackedAccount.id`.
    @Published private(set) var hiddenAccounts: Set<String> {
        didSet { defaults.set(hiddenAccounts.sorted(), forKey: Key.hiddenAccounts) }
    }

    /// Things Settings has to tell the owner once: what an upgrade changed, or why an account was
    /// not imported. Kept until dismissed, since the window is rarely open when they happen.
    @Published private(set) var notices: [String] {
        didSet { defaults.set(notices, forKey: Key.notices) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        menuBarMode = MenuBarMode(stored: defaults.string(forKey: Key.menuBarMode))
        hiddenAccounts = Set(defaults.stringArray(forKey: Key.hiddenAccounts) ?? [])
        notices = defaults.stringArray(forKey: Key.notices) ?? []
    }

    func isInMenuBar(_ account: TrackedAccount) -> Bool { !hiddenAccounts.contains(account.id) }

    func setInMenuBar(_ shown: Bool, _ account: TrackedAccount) {
        if shown { hiddenAccounts.remove(account.id) } else { hiddenAccounts.insert(account.id) }
    }

    func hide(_ ids: Set<String>) { hiddenAccounts.formUnion(ids) }

    func addNotice(_ text: String) {
        if !notices.contains(text) { notices.append(text) }
    }

    func dismissNotices() { notices = [] }
}
