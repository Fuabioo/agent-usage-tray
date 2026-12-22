import AppKit
import Foundation
@testable import AgentUsageMenuBar

/// Monday 21 December 2026, 5:10 pm in Costa Rica.
let fixedNow = ISO8601DateFormatter().date(from: "2026-12-21T23:10:00Z")!

func hours(_ count: Double) -> Date { fixedNow.addingTimeInterval(count * 3_600) }

/// A CLI that keeps its config in memory and answers from readings filed by login folder.
final class StubCLI: UsageCLI {
    var onNotice: ((String) -> Void)?
    var document: ConfigDocument
    var readings: [String: Reading] = [:]
    var found: [FoundLogin] = []
    var configError: CLIError?
    var usageError: CLIError?
    /// Runs in the middle of a poll, between the account list and the numbers.
    var duringUsage: (() -> Void)?
    /// Answers for names that must be refused.
    var refusals: [String: String] = [:]
    var refusalReason: String?
    private(set) var log: [String] = []
    private let lock = NSRecursiveLock()

    init(_ accounts: [TrackedAccount], workDays: Int = 4) {
        document = ConfigDocument(path: "~/.config/agent-usage/config.json", workDays: workDays, accounts: accounts)
    }

    private func locked<T>(_ entry: String, _ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        log.append(entry)
        return try work()
    }

    private func report(_ accounts: [TrackedAccount]) -> UsageReport {
        UsageReport(now: fixedNow, workDays: document.workDays, dailyBudget: 100 / Double(document.workDays),
                    accounts: accounts.compactMap { account in
                        readings[account.id].map { reading in
                            var copy = reading
                            copy.name = account.name
                            copy.label = account.displayLabel
                            return copy
                        }
                    })
    }

    func usage(fresh: Bool) throws -> UsageReport {
        try locked("usage") {
            if let usageError { throw usageError }
            duringUsage?()
            duringUsage = nil
            return report(document.accounts)
        }
    }

    func usage(account: String) throws -> UsageReport {
        try locked("usage \(account)") {
            if let usageError { throw usageError }
            return report(document.accounts.filter { $0.name == account })
        }
    }

    func config() throws -> ConfigDocument {
        try locked("config") {
            if let configError { throw configError }
            return document
        }
    }

    func findLogins() throws -> [FoundLogin] { locked("find") { found } }
    func version() throws -> VersionDocument { VersionDocument(version: "0.2.0", commit: "f12ebda") }

    private func check(_ name: String) throws {
        if let message = refusals[name] { throw CLIError(kind: .refused, message: message, reason: refusalReason) }
        if let owner = document.accounts.first(where: { $0.name == name }) {
            throw CLIError(kind: .refused, message: "\"\(name)\" is already the name of \(owner.displayDir).")
        }
    }

    func add(name: String, dir: String, label: String?) throws {
        try locked("add \(name)") {
            try check(name)
            let agent = dir.contains("codex") ? "codex" : "claude"
            document.accounts.append(TrackedAccount(name: name, agent: agent, dir: dir, label: label))
        }
    }

    func remove(name: String) throws {
        locked("remove \(name)") { document.accounts.removeAll { $0.name == name } }
    }

    func rename(from: String, to: String, label: String) throws {
        try locked("rename \(from) \(to)") {
            if from != to { try check(to) }
            guard let index = document.accounts.firstIndex(where: { $0.name == from }) else { return }
            document.accounts[index].name = to
            document.accounts[index].label = label
        }
    }

    func setOrder(_ names: [String]) throws {
        locked("order \(names.joined(separator: ","))") {
            document.accounts.sort { names.firstIndex(of: $0.name)! < names.firstIndex(of: $1.name)! }
        }
    }

    func setWorkDays(_ days: Int) throws { locked("work_days \(days)") { document.workDays = days } }
}

/// The accounts and numbers the design is drawn with.
enum Sample {
    static let claude = TrackedAccount(name: "claude", agent: "claude", dir: "~/.claude")
    static let codex = TrackedAccount(name: "codex", agent: "codex", dir: "~/.codex")
    static let personal = TrackedAccount(name: "personal", agent: "claude", dir: "~/.claude-personal")
    static let work = TrackedAccount(name: "work", agent: "claude", dir: "~/.claude-work")
    static let codexTeam = TrackedAccount(name: "codex-team", agent: "codex", dir: "~/.codex-team", label: "Codex team")
    static let client = TrackedAccount(name: "client", agent: "claude", dir: "~/.claude-client")

    /// The stub's budget is 25% a day, so `left` plus `used` is 25 times `day`.
    static func live(
        _ verdict: Verdict, left: Double, _ pace: PaceColor, used: Double, day: Int = 3, resets: Double,
        near: Reading.Near? = nil, burn: Reading.Burn? = nil
    ) -> Reading {
        Reading(name: "", agent: "claude", label: "", verdict: verdict, summary: "", health: .live,
                readAt: fixedNow, today: .init(leftPct: left, pace: pace, day: day),
                week: .init(usedPct: used, resetsAt: hours(resets)), near: near, burn: burn)
    }

    static func last5h(_ used: Double, _ pace: PaceColor = .green) -> Reading.Near {
        .init(kind: "last_5h", usedPct: used, pace: pace)
    }

    static func session(_ used: Double, _ pace: PaceColor = .green) -> Reading.Near {
        .init(kind: "session", usedPct: used, pace: pace)
    }

    static let claudeLive = live(.ok, left: 33, .green, used: 42, resets: 74.834, near: last5h(6))
    static let codexOver = live(.over, left: -5, .red, used: 55, day: 2, resets: 114.9167, near: last5h(11),
                                burn: .init(pctPerDay: 53, outAt: hours(20)))
    static let codexFine = live(.ok, left: 19, .green, used: 31, day: 2, resets: 114.9167, near: last5h(4))
    static let personalLive = live(.ok, left: 53, .surplus, used: 22, resets: 89.8167, near: session(20))
    static let personalCached = Reading(
        name: "", agent: "claude", label: "", verdict: .cached, summary: "Cached.", health: .cached,
        readAt: hours(-15.9166), week: .init(usedPct: 22, resetsAt: hours(89.8167)),
        near: .init(kind: "session", usedPct: 20), problem: .init(kind: "network", message: "Timed out."))
    static let codexLimited = Reading(
        name: "", agent: "codex", label: "", verdict: .cached, summary: "Cached.", health: .cached,
        readAt: hours(-0.25), week: .init(usedPct: 55, resetsAt: hours(114.9167)),
        near: .init(kind: "last_5h", usedPct: 11),
        problem: .init(kind: "rate_limited", message: "Rate limited, next try 5:25 pm",
                       retryAt: hours(0.25)))
    static let personalSignedOut = Reading(
        name: "", agent: "claude", label: "", verdict: .error,
        summary: "Signed out. Sign in: CLAUDE_CONFIG_DIR=~/.claude-personal claude", health: .expired,
        signIn: "CLAUDE_CONFIG_DIR=~/.claude-personal claude auth login")

    static func cli(_ pairs: [(TrackedAccount, Reading)]) -> StubCLI {
        let cli = StubCLI(pairs.map(\.0))
        for (account, reading) in pairs {
            var copy = reading
            copy.agent = account.agent
            cli.readings[account.id] = copy
        }
        return cli
    }

    static func normal() -> StubCLI {
        cli([(claude, claudeLive), (codex, codexOver), (personal, personalCached)])
    }

    static func six() -> StubCLI {
        cli([(claude, claudeLive), (codex, codexOver), (personal, personalCached),
             (work, live(.tight, left: 8, .yellow, used: 67, resets: 44.8, near: session(38))),
             (codexTeam, live(.ok, left: 32, .green, used: 18, day: 2, resets: 138, near: last5h(3))),
             (client, live(.ok, left: 42, .surplus, used: 8, day: 2, resets: 126.5, near: session(0)))])
    }
}

/// Draw in Costa Rica's time, with the agents' logos from the source tree instead of an app bundle.
@MainActor func prepareForDrawing() {
    NSTimeZone.default = TimeZone(identifier: "America/Costa_Rica")!
    AgentAssets.directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/agents")
    _ = NSApplication.shared
}

/// Preferences in a suite of their own, so no test can reach the installed app's.
func temporarySettings() -> AppSettings {
    AppSettings(defaults: temporaryDefaults())
}

func temporaryDefaults() -> UserDefaults {
    // A path as the suite name keeps the file out of ~/Library/Preferences.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-usage-\(UUID().uuidString)")
    return UserDefaults(suiteName: file.path)!
}

struct TimedOut: Error {}

/// Let the main queue run until `condition` holds.
@MainActor func wait(until condition: () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw TimedOut()
}

@MainActor func loadedStore(
    _ cli: StubCLI, settings: AppSettings = temporarySettings(), clock: @escaping () -> Date = { fixedNow }
) async throws -> UsageStore {
    let store = UsageStore(settings: settings, cli: cli, clock: clock)
    store.refresh()
    try await wait { !store.isPolling }
    return store
}
