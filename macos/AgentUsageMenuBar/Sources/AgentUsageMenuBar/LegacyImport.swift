import Foundation

/// Moves the extra Claude Code logins, the work days and the menu bar choices that version 0.1 kept
/// in `UserDefaults` to where they live now.
///
/// It runs before the first poll, one CLI call at a time. Each login is ticked off only once the CLI
/// lists its folder, so an interrupted import resumes with what is left and never brings back an
/// account the owner has since stopped tracking. The old keys are read and never written.
struct LegacyImport {
    struct Account: Codable, Equatable {
        var id: String
        var label: String
        var configDir: String
        var keychainService: String?

        var key: String { AccountIdentity.key(agent: "claude", dir: configDir) }

        /// The Keychain service, when it is not the one Claude Code derives from the folder. The CLI
        /// only reads the derived one, so such a login cannot be read as the same account.
        var foreignService: String? {
            guard let service = keychainService?.trimmingCharacters(in: .whitespaces), !service.isEmpty,
                  service != AccountIdentity.keychainService(claudeFolder: configDir) else { return nil }
            return service
        }

        /// `claude-personal` becomes `personal`.
        var shortName: String {
            id.hasPrefix("claude-") ? String(id.dropFirst("claude-".count)) : id
        }
    }

    struct Outcome: Equatable {
        /// Accounts that start out of the menu bar.
        var hidden: Set<String> = []
        var notices: [String] = []
    }

    enum Key {
        static let done = "legacyImportDone"
        static let handled = "legacyImportedAccounts"
        static let workDaysDone = "legacyWorkDaysImported"
        static let visibilityDone = "legacyVisibilityImported"
        static let accounts = "claudeAccounts"
        static let workDays = "workDays"
        static let disabled = "disabledAgentIDs"
        static let selected = "selectedAgentID"
    }

    let defaults: UserDefaults
    let cli: UsageCLI

    var isDone: Bool { defaults.bool(forKey: Key.done) }

    /// Throws when the config cannot be read, or an account could not be confirmed for a reason that
    /// may pass. The import stays open in both cases.
    func run() throws -> Outcome {
        var outcome = Outcome()
        guard !isDone else { return outcome }
        var config = try cli.config()
        let accounts = try storedAccounts()
        var handled = Set(defaults.stringArray(forKey: Key.handled) ?? [])
        var refusals: [String] = []

        for account in accounts where !handled.contains(account.id) {
            if config.accounts.contains(where: { $0.id == account.key }) {
                // Already tracked, whatever it is called.
            } else if let service = account.foreignService {
                outcome.notices.append(
                    "\(account.label) was not imported. It reads the Keychain service \"\(service)\", but "
                        + "\(account.configDir) belongs to "
                        + "\"\(AccountIdentity.keychainService(claudeFolder: account.configDir))\", "
                        + "so its numbers could be another login's.")
            } else {
                do {
                    try add(account, config: config)
                } catch let error as CLIError where error.kind == .refused {
                    refusals.append("\(account.label) could not be imported: \(error.message)")
                    continue
                }
                config = try cli.config()
                guard config.accounts.contains(where: { $0.id == account.key }) else {
                    refusals.append("\(account.label) could not be imported: agent-usage does not list it.")
                    continue
                }
            }
            handled.insert(account.id)
            defaults.set(handled.sorted(), forKey: Key.handled)
        }

        if !defaults.bool(forKey: Key.workDaysDone) {
            if let days = defaults.object(forKey: Key.workDays) as? Int {
                let clamped = min(max(days, 1), 7)
                if clamped != config.workDays { try cli.setWorkDays(clamped) }
            }
            defaults.set(true, forKey: Key.workDaysDone)
        }

        if !defaults.bool(forKey: Key.visibilityDone) {
            outcome.hidden = hiddenAccounts(accounts, config: config)
            defaults.set(true, forKey: Key.visibilityDone)
        }
        outcome.notices += refusals
        if refusals.isEmpty { defaults.set(true, forKey: Key.done) }
        return outcome
    }

    /// Add under the short name, or under the full old id when the CLI refuses the short one.
    private func add(_ account: Account, config: ConfigDocument) throws {
        let folder = Paths.expand(account.configDir)
        do {
            try cli.add(name: account.shortName, dir: folder, label: account.label)
        } catch let error as CLIError where error.kind == .refused && account.shortName != account.id {
            do {
                try cli.add(name: account.id, dir: folder, label: account.label)
            } catch let second as CLIError where second.kind == .refused {
                throw error
            }
        }
    }

    private func storedAccounts() throws -> [Account] {
        guard let data = defaults.data(forKey: Key.accounts) else { return [] }
        guard let accounts = try? JSONDecoder().decode([Account].self, from: data) else {
            throw CLIError(kind: .failed, message: "The accounts saved by the old app could not be read.")
        }
        return accounts
    }

    /// Agents that were switched off, plus every other account when the old app showed only one.
    private func hiddenAccounts(_ accounts: [Account], config: ConfigDocument) -> Set<String> {
        func key(oldID: String) -> String? {
            if oldID == "claude" || oldID == "codex" { return AccountIdentity.key(agent: oldID, dir: nil) }
            return accounts.first { $0.id == oldID }?.key
        }
        let tracked = config.accounts.map(\.id)
        var hidden = Set((defaults.stringArray(forKey: Key.disabled) ?? []).compactMap(key))
        if defaults.string(forKey: AppSettings.Key.menuBarMode) == "selectedAgent" {
            let selected = defaults.string(forKey: Key.selected).flatMap(key)
            let shown = tracked.first { $0 == selected && !hidden.contains($0) }
                ?? tracked.first { !hidden.contains($0) }
            hidden.formUnion(tracked.filter { $0 != shown })
        }
        return hidden.intersection(tracked)
    }
}
