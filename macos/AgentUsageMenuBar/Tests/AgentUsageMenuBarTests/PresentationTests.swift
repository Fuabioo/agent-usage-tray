import Foundation
import Testing
@testable import AgentUsageMenuBar

@MainActor struct PresentationTests {
    private func headline(_ pairs: [(TrackedAccount, Reading)]) async throws -> Headline {
        let store = try await loadedStore(Sample.cli(pairs))
        return Headline(rows: store.rows, blockingError: nil, hasConfig: true)
    }

    @Test func theHeadlineNamesTheMostRoom() async throws {
        let normal = try await headline([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexOver),
            (Sample.personal, Sample.personalCached)])
        #expect(normal.text == "Keep going on Claude Code")
        #expect(normal.detail == "Codex is over. Personal is cached.")
    }

    @Test func aBlockedNearTermWindowIsNeverRecommended() async throws {
        let full = Sample.live(.out, left: 60, .surplus, used: 10, resets: 80, near: Sample.session(100, .red))
        let result = try await headline([(Sample.personal, full), (Sample.claude, Sample.claudeLive)])
        #expect(result.text == "Keep going on Claude Code")
        let only = try await headline([(Sample.personal, full)])
        #expect(only.text == "Slow down")
        #expect(only.detail == "Personal's session is full.")
    }

    @Test func slowDownNamesTheFirstReset() async throws {
        let result = try await headline([(Sample.codex, Sample.codexOver)])
        #expect(result.text == "Slow down")
        #expect(result.detail == "Codex resets Sat.")
    }

    @Test func cachedNumbersAreNeverRecommended() async throws {
        let result = try await headline([(Sample.personal, Sample.personalCached)])
        #expect(result.text == "No live reading")
        #expect(result.pace == nil)
    }

    @Test func aRateLimitSaysWhenItTriesAgain() async throws {
        let rows = try await loadedStore(Sample.cli([(Sample.codex, Sample.codexLimited)])).rows
        let note = RowNote(rows[0], now: fixedNow, isPolling: false)
        #expect(note?.text.hasSuffix("next try 5:25 pm") == true)
        #expect(note?.action == nil)
    }

    @Test func theMenuBarKeepsCachedNumbersNeutral() async throws {
        let rows = try await loadedStore(Sample.normal()).rows
        let all = MenuBarContent(rows: rows, mode: .all)
        #expect(all.accounts.map(\.week?.text) == ["42%", "55%", "22%"])
        #expect(all.accounts[2].isCached && all.accounts[2].pace == nil && all.accounts[2].week?.pace == nil)
        let offPace = MenuBarContent(rows: rows, mode: .offPace)
        #expect(offPace.accounts.map(\.week?.text) == [nil, "55%", nil])
        #expect(offPace.accounts[2].isCached)
        #expect(MenuBarContent(rows: rows, mode: .icons).accounts.allSatisfy { $0.week == nil })
        #expect(MenuBarContent(rows: [], mode: .all).label == "Agent Usage")
    }

    @Test(arguments: [
        ("iconOnly", MenuBarMode.icons), ("worstMetric", .offPace), ("iconWorst", .offPace),
        ("onlyAttention", .offPace), ("perAgentPercent", .all), ("perAgentBoth", .all),
        ("selectedAgent", .all), ("off-pace", .offPace), ("nonsense", .all),
    ])
    func storedModesMap(stored: String, mode: MenuBarMode) {
        #expect(MenuBarMode(stored: stored) == mode)
    }

    @Test(arguments: [("~/.claude-work", "work"), ("~/clients/acme/.claude", "acme"), ("~/.codex-team", "team")])
    func foldersSuggestNames(folder: String, name: String) {
        #expect(AddAccountSheet.Candidate.name(forFolder: folder) == name)
    }
}

struct ProcessCLITests {
    /// A stand-in for the CLI that prints `output` and records its arguments.
    private func script(_ output: String, status: Int = 0) throws -> (ProcessCLI, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("arguments")
        try output.write(to: folder.appendingPathComponent("output"), atomically: true, encoding: .utf8)
        let file = folder.appendingPathComponent("agent-usage")
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > '\(log.path)'
        cat '\(folder.path)/output'
        exit \(status)
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (ProcessCLI(executable: file), log)
    }

    @Test func aReportIsReadEvenWhenTheStatusIsOne() throws {
        let (cli, _) = try script("""
            {"now": "2026-12-21T23:10:00Z", "work_days": 4, "daily_budget": 25, "accounts": [
              {"name": "claude", "agent": "claude", "label": "Claude Code", "verdict": "ok", "summary": "x",
               "health": "live", "read_at": "2026-12-21T23:10:00.5Z",
               "today": {"left_pct": 33, "pace": "green", "day": 3},
               "week": {"used_pct": 42, "resets_at": "2026-12-25T02:00:00Z"},
               "near": {"kind": "last_5h", "used_pct": 6, "pace": "green"}}]}
            """, status: 1)
        let reading = try #require(try cli.usage(fresh: true).accounts.first)
        #expect(reading.week?.usedPct == 42)
        #expect(reading.near?.kind == "last_5h")
    }

    @Test func refusalsKeepTheirKindAndWords() throws {
        let (cli, _) = try script(
            #"{"error": {"kind": "config", "message": "unknown key", "path": "~/x.json", "line": 3}}"#, status: 2)
        #expect(throws: CLIError(kind: .config, message: "unknown key", reason: "config", path: "~/x.json", line: 3)) {
            try cli.config()
        }
    }

    @Test func textThatLooksLikeAnOptionIsNotSent() throws {
        let (cli, log) = try script("{}")
        #expect(throws: CLIError.self) { try cli.add(name: "--help", dir: "/x", label: nil) }
        #expect(!FileManager.default.fileExists(atPath: log.path))
        try cli.add(name: "work", dir: "/x y", label: "--Work")
        #expect(try String(contentsOf: log, encoding: .utf8) == "add\n--label=--Work\n--json\nwork\n/x y\n")
    }

    @Test func aMissingCommandIsSaidSo() {
        let cli = ProcessCLI(executable: URL(fileURLWithPath: "/nonexistent/agent-usage"))
        #expect { try cli.config() } throws: { ($0 as? CLIError)?.kind == .missing }
    }
}

struct CommandLinkTests {
    private let home: URL
    private let cli: URL
    private let link: CommandLink

    init() throws {
        let files = FileManager.default
        home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        cli = home.appendingPathComponent("App.app/Contents/MacOS/agent-usage")
        try Self.makeCommand(at: cli)
        link = CommandLink(bundledCLI: cli, home: home, defaults: temporaryDefaults())
    }

    private static func makeCommand(at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private var path: [String] { ["/usr/bin", home.appendingPathComponent(".local/bin").path] }

    @Test func installThenRemove() throws {
        #expect(link.status(path: path) == .notOnPath)
        try link.install()
        #expect(link.status(path: path) == .linked(path: link.ownLink.path, isOurs: true))
        #expect(link.status(path: ["/usr/bin"]) == .linkedOffPath)
        try link.remove()
        #expect(link.status(path: path) == .notOnPath)
    }

    @Test func aMovedAppIsRepaired() throws {
        try link.install()
        let moved = home.appendingPathComponent("Moved.app/Contents/MacOS/agent-usage")
        try Self.makeCommand(at: moved)
        try FileManager.default.removeItem(at: cli)
        let current = CommandLink(bundledCLI: moved, home: home, defaults: link.defaults)
        #expect(current.status(path: path) == .broken(path: link.ownLink.path, isOurs: true))
        try current.install()
        #expect(current.status(path: path) == .linked(path: link.ownLink.path, isOurs: true))
    }

    @Test func aFileOfTheOwnersIsNeverReplaced() throws {
        try Self.makeCommand(at: link.ownLink)
        #expect(link.status(path: path) == .shadowed(path: link.ownLink.path))
        #expect(throws: (any Error).self) { try link.install() }
        try link.remove()
        #expect(FileManager.default.fileExists(atPath: link.ownLink.path))
    }
}
