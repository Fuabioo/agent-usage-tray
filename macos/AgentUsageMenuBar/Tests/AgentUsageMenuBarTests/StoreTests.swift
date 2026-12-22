import Foundation
import Testing
@testable import AgentUsageMenuBar

@MainActor struct StoreTests {
    @Test func readingsFollowTheLoginWhenNamesSwap() async throws {
        let cli = Sample.cli([(Sample.claude, Sample.claudeLive), (Sample.personal, Sample.personalLive)])
        // The two names trade places after the account list was read.
        cli.duringUsage = { [unowned cli] in
            cli.document.accounts[0].name = "personal"
            cli.document.accounts[1].name = "claude"
        }
        let store = try await loadedStore(cli)
        let used = Dictionary(uniqueKeysWithValues: store.rows.map { ($0.id, $0.numbers?.week?.usedPct) })
        #expect(used[Sample.claude.id] == 42)
        #expect(used[Sample.personal.id] == 22)
    }

    @Test func anOldReadingStopsCountingAsLive() async throws {
        var now = fixedNow
        let store = try await loadedStore(Sample.normal(), clock: { now })
        #expect(store.rows[0].live != nil)
        now = fixedNow.addingTimeInterval(UsageStore.liveFor)
        store.tick()
        #expect(store.rows[0].live == nil)
        #expect(store.rows[0].numbers?.today == nil)
    }

    @Test func aFailedPollLeavesNothingLive() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        cli.usageError = CLIError(kind: .failed, message: "Boom.")
        store.refresh()
        try await wait { !store.isPolling }
        #expect(store.rows.allSatisfy { $0.live == nil })
        #expect(store.rows[0].numbers?.week?.usedPct == 42)
    }

    @Test func aBrokenConfigBlanksEverything() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        cli.configError = CLIError(kind: .config, message: "unknown key", line: 12)
        store.refresh()
        try await wait { !store.isPolling }
        #expect(store.rows.isEmpty)
        #expect(store.blockingError?.sentence == "Line 12: unknown key.")
    }

    @Test func anAccountLeftOutOfTheReportHasNoReading() async throws {
        let cli = Sample.normal()
        cli.readings[Sample.codex.id] = nil
        let store = try await loadedStore(cli)
        guard case .failed = store.rows[1].state else {
            Issue.record("codex is \(store.rows[1].state)")
            return
        }
    }

    @Test func refreshingOneAccountLeavesTheOthers() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        var fresh = Sample.personalLive
        fresh.agent = "claude"
        cli.readings[Sample.personal.id] = fresh
        store.refresh(Sample.personal)
        try await wait { store.refreshing.isEmpty }
        #expect(store.rows[2].live?.today?.leftPct == 53)
        #expect(cli.log.last { $0.hasPrefix("usage") } == "usage personal")
    }

    @Test func aSlowPollKeepsANewerReading() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        var older = Sample.claudeLive.asCached()
        older.readAt = hours(-1)
        older.week?.usedPct = 10
        cli.readings[Sample.claude.id] = older
        store.refresh()
        try await wait { !store.isPolling }
        #expect(store.rows[0].live?.week?.usedPct == 42)
    }

    @Test func changesGoThroughTheCLI() async throws {
        let cli = Sample.normal()
        let store = try await loadedStore(cli)
        var answer: CLIError??
        store.rename(Sample.personal, to: "codex", label: "Personal") { answer = .some($0) }
        try await wait { answer != nil }
        #expect(answer??.message == "\"codex\" is already the name of ~/.codex.")

        answer = nil
        store.reorder([Sample.personal, Sample.claude, Sample.codex]) { answer = .some($0) }
        #expect(store.rows.first?.id == Sample.personal.id)
        try await wait { answer != nil }
        #expect(cli.document.accounts.map(\.name) == ["personal", "claude", "codex"])

        answer = nil
        store.stopTracking(Sample.codex) { answer = .some($0) }
        try await wait { answer != nil }
        #expect(store.rows.map(\.account.name) == ["personal", "claude"])
    }
}

@MainActor struct LegacyImportTests {
    private func legacyDefaults(service: String? = nil) throws -> UserDefaults {
        let defaults = temporaryDefaults()
        let accounts = [
            LegacyImport.Account(id: "claude-personal", label: "Personal", configDir: "~/.claude-personal",
                                 keychainService: service),
            LegacyImport.Account(id: "claude-work", label: "Work", configDir: "~/.claude-work"),
        ]
        defaults.set(try JSONEncoder().encode(accounts), forKey: LegacyImport.Key.accounts)
        defaults.set(5, forKey: LegacyImport.Key.workDays)
        return defaults
    }

    @Test func accountsAreAddedInOrderBeforeTheFirstPoll() async throws {
        let cli = Sample.cli([(Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexOver)])
        let defaults = try legacyDefaults()
        _ = try await loadedStore(cli, settings: AppSettings(defaults: defaults))
        #expect(cli.log.filter { $0 != "config" } == ["add personal", "add work", "work_days 5", "usage"])
        #expect(defaults.bool(forKey: LegacyImport.Key.done))
    }

    @Test func itRunsOnce() throws {
        let cli = StubCLI([Sample.claude])
        let importer = LegacyImport(defaults: try legacyDefaults(), cli: cli)
        _ = try importer.run()
        try cli.remove(name: "personal")
        _ = try importer.run()
        #expect(cli.document.accounts.map(\.name) == ["claude", "work"])
    }

    @Test func aRefusedNameFallsBackToTheOldOne() throws {
        let cli = StubCLI([Sample.claude])
        cli.refusals = ["personal": "taken"]
        _ = try LegacyImport(defaults: try legacyDefaults(), cli: cli).run()
        #expect(cli.document.accounts.map(\.name) == ["claude", "claude-personal", "work"])
    }

    @Test func aRefusalKeepsTheImportOpen() throws {
        let cli = StubCLI([Sample.claude])
        cli.refusals = ["work": "no", "claude-work": "no"]
        let importer = LegacyImport(defaults: try legacyDefaults(), cli: cli)
        #expect(try importer.run().notices.count == 1)
        #expect(!importer.isDone)
        cli.refusals = [:]
        _ = try importer.run()
        #expect(importer.isDone)
        #expect(cli.document.accounts.map(\.name) == ["claude", "personal", "work"])
    }

    @Test func anAccountWhoseFolderIsGoneIsGivenUpOnce() throws {
        let cli = StubCLI([Sample.claude])
        let defaults = temporaryDefaults()
        let gone = LegacyImport.Account(id: "claude-gone", label: "Gone", configDir: "/nonexistent/.claude-gone")
        defaults.set(try JSONEncoder().encode([gone]), forKey: LegacyImport.Key.accounts)
        cli.refusals = ["gone": "no", "claude-gone": "no"]
        cli.refusalReason = "no_login"
        let importer = LegacyImport(defaults: defaults, cli: cli)
        #expect(try importer.run().notices.count == 1)
        #expect(importer.isDone)
    }

    @Test func anAccountImportedLaterKeepsItsOldVisibility() throws {
        let cli = StubCLI([Sample.claude])
        let defaults = try legacyDefaults()
        defaults.set(["claude", "claude-work"], forKey: LegacyImport.Key.disabled)
        cli.refusals = ["work": "no", "claude-work": "no"]
        let importer = LegacyImport(defaults: defaults, cli: cli)
        #expect(try importer.run().hidden == [Sample.claude.id])
        cli.refusals = [:]
        #expect(try importer.run().hidden == [Sample.work.id])
    }

    @Test func anotherKeychainLoginIsNotImportedUnderTheFolder() throws {
        let cli = StubCLI([Sample.claude])
        let outcome = try LegacyImport(
            defaults: try legacyDefaults(service: "Claude Code-credentials"), cli: cli).run()
        #expect(outcome.notices == [
            "Personal was not imported\nIt uses a login this version cannot read. "
                + "Sign in again from ~/.claude-personal, then add it in Accounts."])
        #expect(cli.document.accounts.map(\.name) == ["claude", "work"])
    }

    @Test func aSingleSelectedAgentHidesTheOthers() throws {
        let defaults = try legacyDefaults()
        defaults.set("selectedAgent", forKey: AppSettings.Key.menuBarMode)
        defaults.set("claude-personal", forKey: LegacyImport.Key.selected)
        let outcome = try LegacyImport(defaults: defaults, cli: StubCLI([Sample.claude, Sample.codex])).run()
        #expect(outcome.hidden == [Sample.claude.id, Sample.codex.id, Sample.work.id])
    }
}

struct ShellPathTests {
    /// A profile that starts a program in the background leaves it holding the shell's output.
    @Test func aProgramLeftRunningDoesNotHoldUpThePathCheck() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = folder.appendingPathComponent("shell")
        try "#!/bin/sh\n/bin/sleep 8 &\necho PATH=/one:/two\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let start = Date()
        #expect(CommandLink.shellPath(shell: shell.path) == ["/one", "/two"])
        #expect(Date().timeIntervalSince(start) < 4)
    }
}
