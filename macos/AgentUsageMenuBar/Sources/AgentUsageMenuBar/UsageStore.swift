import AppKit
import Combine
import Foundation

/// One tracked account with the reading that belongs to it, ready to draw.
struct AccountRow: Identifiable, Equatable {
    enum State: Equatable {
        /// No answer yet.
        case loading
        case live(Reading)
        /// The last known numbers. They carry no pace and no figure for today.
        case cached(Reading)
        case signedOut(Reading)
        /// No reading, for a reason other than the login.
        case failed(message: String)
    }

    var account: TrackedAccount
    var state: State
    var isRefreshing = false

    var id: String { account.id }
    var label: String { account.displayLabel }

    var live: Reading? {
        if case .live(let reading) = state { return reading }
        return nil
    }

    /// The reading whose numbers may be shown, live or cached.
    var numbers: Reading? {
        switch state {
        case .live(let reading), .cached(let reading): return reading
        case .loading, .signedOut, .failed: return nil
        }
    }
}

/// Owns the accounts and their readings. It polls the CLI, sends every change through it, and is the
/// one place that decides which numbers may appear under which name.
///
/// Readings are filed under `TrackedAccount.id`, and a poll only counts when the account list is the
/// same before and after it. Otherwise a name that moved to another login in the meantime would carry
/// that login's numbers.
///
/// Used on the main thread; the CLI runs on background queues.
final class UsageStore: ObservableObject {
    @Published private(set) var config: ConfigDocument?
    /// Why there is nothing trustworthy to show: a broken config or a missing CLI.
    @Published private(set) var blockingError: CLIError?
    @Published private(set) var isPolling = false
    @Published private(set) var refreshing: Set<String> = []
    /// Moves on its own so countdowns stay right and an ageing reading stops counting as live.
    @Published private(set) var now: Date
    @Published private var readings: [String: StoredReading] = [:]
    /// The problem behind the last failed poll, kept until one succeeds.
    @Published private(set) var pollError: CLIError?

    /// A reading together with the budget it was computed against.
    struct StoredReading: Equatable {
        var reading: Reading
        var workDays: Int
        var dailyBudget: Double
    }

    let settings: AppSettings
    private var cli: UsageCLI
    private let clock: () -> Date
    private let queue: DispatchQueue
    /// Counts changes to the account list, so an answer asked for under an older list is dropped.
    private var generation = 0
    private var importAttempted = false
    /// A poll asked for while one was running, and whether it should skip the CLI's cache.
    private var pendingPoll: Bool?
    private var lastPoll: Date?
    private var timers: [Timer] = []

    static let pollInterval: TimeInterval = 300
    /// Age at which a reading stops counting as live: three missed polls.
    static let liveFor: TimeInterval = 900

    init(settings: AppSettings, cli: UsageCLI, clock: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.cli = cli
        self.clock = clock
        now = clock()
        queue = DispatchQueue(label: "agent-usage.cli", qos: .utility, attributes: .concurrent)
        self.cli.onNotice = { [weak settings] text in
            DispatchQueue.main.async { settings?.addNotice(text) }
        }
    }

    // MARK: - What to draw

    /// Every tracked account, in config order.
    var rows: [AccountRow] {
        guard blockingError == nil else { return [] }
        return (config?.accounts ?? []).map { account in
            AccountRow(account: account, state: state(of: account),
                       isRefreshing: refreshing.contains(account.id))
        }
    }

    var menuBarRows: [AccountRow] { rows.filter { settings.isInMenuBar($0.account) } }

    var workDays: Int { config?.workDays ?? 5 }

    func budget(for id: String) -> (days: Int, perDay: Double) {
        guard let stored = readings[id] else { return (workDays, 100 / Double(workDays)) }
        return (stored.workDays, stored.dailyBudget)
    }

    private func state(of account: TrackedAccount) -> AccountRow.State {
        guard let reading = readings[account.id]?.reading else {
            if let pollError, !isPolling { return .failed(message: pollError.message) }
            return .loading
        }
        switch reading.health {
        case .live:
            // Without a time it cannot be shown to be recent, so it does not count as live.
            guard let readAt = reading.readAt, now.timeIntervalSince(readAt) < Self.liveFor else {
                return .cached(reading.asCached())
            }
            return .live(reading)
        case .cached:
            return .cached(reading)
        case .expired:
            return .signedOut(reading)
        case .missing:
            return reading.signIn != nil
                ? .signedOut(reading) : .failed(message: reading.problem?.message ?? reading.summary)
        }
    }

    // MARK: - Polling

    func start() {
        refresh()
        let poll = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
        let tick = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }
        timers = [poll, tick]
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.tick()
                self?.refresh()
            }
    }

    func tick() { now = clock() }

    /// Called when the popover opens: a glance after a long sleep should not wait for the next poll.
    func refreshIfOld() {
        tick()
        if let lastPoll, now.timeIntervalSince(lastPoll) < 60 { return }
        refresh()
    }

    /// Poll every account. `fresh` skips the CLI's own cache.
    func refresh(fresh: Bool = false) {
        guard !isPolling else {
            pendingPoll = fresh || pendingPoll == true
            return
        }
        isPolling = true
        let generation = generation
        let importer = importAttempted ? nil : LegacyImport(defaults: settings.defaults, cli: cli)
        queue.async { [cli, weak self] in
            // The import is applied before the numbers are asked for, which can take minutes: by then
            // it is already recorded as done.
            let onImport = { imported in DispatchQueue.main.async { self?.applyImport(imported) } }
            let outcome = Self.poll(cli: cli, importer: importer, fresh: fresh, onImport: onImport) { config in
                DispatchQueue.main.async { self?.show(config, generation: generation) }
            }
            DispatchQueue.main.async { self?.finish(outcome, generation: generation) }
        }
    }

    private typealias PollOutcome = Result<(ConfigDocument, UsageReport), CLIError>

    private static func poll(
        cli: UsageCLI, importer: LegacyImport?, fresh: Bool,
        onImport: (Result<LegacyImport.Outcome, CLIError>) -> Void, onConfig: (ConfigDocument) -> Void
    ) -> PollOutcome {
        if let importer {
            let attempt = Result { try importer.run() }.mapError(asCLIError)
            onImport(attempt)
            if case .failure(let error) = attempt, error.kind != .failed { return .failure(error) }
        }
        do {
            var before = try cli.config()
            onConfig(before)
            for _ in 0..<3 {
                let report = try cli.usage(fresh: fresh)
                let after = try cli.config()
                if after.accounts == before.accounts {
                    return .success((after, report))
                }
                before = after
            }
            return .failure(CLIError(
                kind: .failed, message: "The account list kept changing during the reading."))
        } catch {
            return .failure(asCLIError(error))
        }
    }

    private static func asCLIError(_ error: Error) -> CLIError {
        error as? CLIError ?? CLIError(kind: .failed, message: error.localizedDescription)
    }

    /// Show the account list as soon as it is known, so rows hold their place while they load.
    private func show(_ document: ConfigDocument, generation: Int) {
        guard generation == self.generation else { return }
        adopt(document)
    }

    private func finish(_ outcome: PollOutcome, generation: Int) {
        isPolling = false
        now = clock()
        lastPoll = now
        if generation == self.generation {
            switch outcome {
            case .success(let (document, report)):
                adopt(document)
                pollError = nil
                for account in document.accounts {
                    store(report.accounts.first { $0.name == account.name }, for: account, from: report)
                }
            case .failure(let error):
                fail(error)
            }
        }
        if pendingPoll != nil || generation != self.generation {
            let fresh = pendingPoll == true
            pendingPoll = nil
            refresh(fresh: fresh)
        }
    }

    private func applyImport(_ imported: Result<LegacyImport.Outcome, CLIError>) {
        switch imported {
        case .success(let outcome):
            importAttempted = true
            settings.hide(outcome.hidden)
            outcome.notices.forEach(settings.addNotice)
        case .failure(let error) where error.kind == .failed:
            importAttempted = true
            settings.addNotice(error.message)
        case .failure:
            break // The config or the CLI is unusable; the next poll tries the import again.
        }
    }

    /// Take over a new account list. Readings of accounts that left it are forgotten.
    private func adopt(_ document: ConfigDocument) {
        blockingError = nil
        if config != document { config = document }
        let tracked = Set(document.accounts.map(\.id))
        if readings.keys.contains(where: { !tracked.contains($0) }) {
            readings = readings.filter { tracked.contains($0.key) }
        }
    }

    private func store(_ reading: Reading?, for account: TrackedAccount, from report: UsageReport) {
        let reading = reading.flatMap { $0.agent == account.agent ? $0 : nil } ?? Reading(
            name: account.name, agent: account.agent, label: account.displayLabel, verdict: .error,
            summary: "agent-usage gave no reading for this account.", health: .missing)
        // A slow poll can finish after a refresh of one account that read newer numbers.
        if let kept = readings[account.id]?.reading.readAt, let readAt = reading.readAt,
           readAt < kept, kept <= now { return }
        readings[account.id] = StoredReading(
            reading: reading, workDays: report.workDays, dailyBudget: report.dailyBudget)
    }

    /// Nothing that was read before a failure may keep looking live.
    private func fail(_ error: CLIError) {
        switch error.kind {
        case .config, .missing:
            blockingError = error
            readings = [:]
        case .failed, .refused:
            pollError = error
            readings = readings.mapValues { stored in
                var copy = stored
                copy.reading = stored.reading.asCached()
                return copy
            }
        }
    }

    /// Read one account live and leave the others as they are.
    func refresh(_ account: TrackedAccount) {
        guard !refreshing.contains(account.id) else { return }
        refreshing.insert(account.id)
        let generation = generation
        queue.async { [cli, weak self] in
            let result = Result { () -> (ConfigDocument, UsageReport) in
                let report = try cli.usage(account: account.name)
                return (try cli.config(), report)
            }.mapError(Self.asCLIError)
            DispatchQueue.main.async {
                self?.finish(result, of: account, generation: generation)
            }
        }
    }

    private func finish(
        _ result: Result<(ConfigDocument, UsageReport), CLIError>, of account: TrackedAccount, generation: Int
    ) {
        refreshing.remove(account.id)
        now = clock()
        guard generation == self.generation else { return }
        switch result {
        case .success(let (document, report)):
            // The name must have meant this login before the call and still mean it after.
            guard document.accounts.contains(where: { $0.id == account.id && $0.name == account.name }),
                  let reading = report.accounts.first(where: { $0.name == account.name })
            else { return refresh() }
            adopt(document)
            store(reading, for: account, from: report)
        case .failure(let error) where error.kind == .refused:
            refresh()
        case .failure(let error) where error.kind == .failed:
            if var stored = readings[account.id] {
                stored.reading = stored.reading.asCached()
                readings[account.id] = stored
            }
        case .failure(let error):
            fail(error)
        }
    }

    // MARK: - Changes

    /// Run one change through the CLI, then take over the account list it left behind. The completion
    /// gets the CLI's refusal, or nil.
    private func change(
        _ work: @escaping (UsageCLI) throws -> Void, completion: @escaping (CLIError?) -> Void
    ) {
        generation += 1
        changes.async { [cli, weak self] in
            let failure = Self.failure { try work(cli) }
            let document = Result { try cli.config() }.mapError(Self.asCLIError)
            DispatchQueue.main.async {
                guard let self else { return }
                self.generation += 1
                switch document {
                case .success(let document): self.adopt(document)
                case .failure(let error): self.fail(error)
                }
                completion(failure)
                self.refresh()
            }
        }
    }

    /// Changes run one at a time and never wait for a poll.
    private let changes = DispatchQueue(label: "agent-usage.changes", qos: .userInitiated)

    private static func failure(_ work: () throws -> Void) -> CLIError? {
        do {
            try work()
            return nil
        } catch {
            return asCLIError(error)
        }
    }

    func findLogins(completion: @escaping (Result<[FoundLogin], CLIError>) -> Void) {
        changes.async { [cli] in
            let result = Result { try cli.findLogins() }.mapError(Self.asCLIError)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func add(name: String, dir: String, label: String, completion: @escaping (CLIError?) -> Void) {
        change({ try $0.add(name: name, dir: Paths.expand(dir), label: label.isEmpty ? nil : label) },
               completion: completion)
    }

    func stopTracking(_ account: TrackedAccount, completion: @escaping (CLIError?) -> Void) {
        change({ cli in
            try Self.confirm(account, cli)
            try cli.remove(name: account.name)
        }, completion: completion)
    }

    func rename(
        _ account: TrackedAccount, to name: String, label: String, completion: @escaping (CLIError?) -> Void
    ) {
        change({ cli in
            try Self.confirm(account, cli)
            try cli.rename(from: account.name, to: name, label: label)
        }, completion: completion)
    }

    /// The CLI addresses accounts by name, so make sure the name still means the login on screen.
    private static func confirm(_ account: TrackedAccount, _ cli: UsageCLI) throws {
        guard try cli.config().accounts.contains(where: { $0.id == account.id && $0.name == account.name })
        else {
            throw CLIError(kind: .refused,
                           message: "\(account.displayLabel) was changed elsewhere. Try again.")
        }
    }

    /// The list moves at once and falls back to the CLI's order if it refuses.
    func reorder(_ accounts: [TrackedAccount], completion: @escaping (CLIError?) -> Void) {
        config?.accounts = accounts
        change({ try $0.setOrder(accounts.map(\.name)) }, completion: completion)
    }

    func setWorkDays(_ days: Int, completion: @escaping (CLIError?) -> Void) {
        config?.workDays = days
        change({ try $0.setWorkDays(days) }, completion: completion)
    }

    func version(completion: @escaping (VersionDocument?) -> Void) {
        queue.async { [cli] in
            let version = try? cli.version()
            DispatchQueue.main.async { completion(version) }
        }
    }
}
