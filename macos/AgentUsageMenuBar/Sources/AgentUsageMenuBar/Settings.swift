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
        case .offPace: return "Every icon. A number only for accounts low on today's pace, or over it."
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

/// One thing Settings has to tell the owner: what happened, then why. It is stored as one string,
/// the two parts on separate lines.
struct Notice: Equatable {
    var title: String
    var detail: String?

    /// A long text without a title of its own, such as a note the CLI printed, becomes the detail.
    init(stored: String) {
        let lines = stored.split(separator: "\n", maxSplits: 1).map(String.init)
        if lines.count == 2 {
            title = lines[0]
            detail = lines[1]
        } else if stored.count <= 60 {
            title = stored.hasSuffix(".") ? String(stored.dropLast()) : stored
        } else {
            title = "A note from agent-usage"
            detail = stored
        }
    }

    static func text(_ title: String, because detail: String) -> String { "\(title)\n\(detail)" }
}

/// What the legend of the Menu bar pane says. Its two example numbers are taken from the preview
/// above it when it shows any, so the legend points at something on screen.
struct MenuBarLegend: Equatable {
    var left = "33%"
    var over = "\u{2212}5%"

    static let leftMeaning = "Left today, in % of the week"
    static let overMeaning = "Over today's pace"
    static let staleMeaning = "Stale: could not refresh"
    static let missingMeaning = "Signed out, or no reading"
    static let colors: [(pace: PaceColor, meaning: String)] = [
        (.surplus, "Ahead"), (.green, "On pace"), (.yellow, "Low"), (.red, "Nearly out, or over"),
    ]

    init(_ content: MenuBarContent) {
        let numbers = content.accounts.compactMap(\.number?.text)
        if let shown = numbers.first(where: { !$0.hasPrefix("\u{2212}") && $0 != "0%" }) { left = shown }
        if let shown = numbers.first(where: { $0.hasPrefix("\u{2212}") }) { over = shown }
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
