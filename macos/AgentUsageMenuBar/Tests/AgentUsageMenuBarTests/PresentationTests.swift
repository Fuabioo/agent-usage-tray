import Foundation
import Testing
@testable import AgentUsageMenuBar

@MainActor struct PresentationTests {
    private func rows(_ pairs: [(TrackedAccount, Reading)]) async throws -> [AccountRow] {
        try await loadedStore(Sample.cli(pairs)).rows
    }

    private func headline(_ pairs: [(TrackedAccount, Reading)]) async throws -> Headline {
        Headline(rows: try await rows(pairs), blockingError: nil, hasConfig: true, now: fixedNow)
    }

    /// One account whose only reading is old, read `seconds` ago; nil for no time at all.
    private func staleRow(readSecondsAgo seconds: TimeInterval?) async throws -> AccountRow {
        var reading = Sample.personalCached
        reading.readAt = seconds.map { fixedNow.addingTimeInterval(-$0) }
        return try await rows([(Sample.personal, reading)])[0]
    }

    @Test func theHeadlineNamesTheMostRoom() async throws {
        let normal = try await headline([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexOver),
            (Sample.personal, Sample.personalCached)])
        #expect(normal.text == "Keep going on Claude Code")
        #expect(normal.detail == "Codex is 5% over today's pace. Personal's reading is 16h old.")
    }

    @Test func theHeadlineSaysWhatHoldsEachAccountBack() async throws {
        let tight = Sample.live(.tight, left: 8, .yellow, used: 67, resets: 44.8, near: Sample.session(38))
        let nearlyFull = Sample.live(.tight, left: 40, .green, used: 35, resets: 80, near: Sample.session(85, .red))
        let burning = Sample.live(.tight, left: 24, .green, used: 26, day: 2, resets: 100, near: Sample.last5h(26, .red))
        let usedUp = Sample.live(.out, left: -25, .red, used: 100, resets: 30, near: Sample.last5h(9))
        let atTheLine = Sample.live(.over, left: -0.2, .red, used: 75.2, resets: 60)
        let result = try await headline([
            (Sample.claude, Sample.claudeLive), (Sample.work, tight), (Sample.personal, nearlyFull),
            (Sample.codex, burning), (Sample.codexTeam, usedUp), (Sample.client, atTheLine),
        ])
        #expect(result.detail == "Work has 8% left today. Personal's 5h limit is nearly full. "
            + "Codex used 26% of its week in the last 5h. Codex team is used up. Client has nothing left today.")
    }

    @Test func aBlockedNearTermWindowIsNeverRecommended() async throws {
        let full = Sample.live(.out, left: 65, .surplus, used: 10, resets: 80, near: Sample.session(100, .red))
        let result = try await headline([(Sample.personal, full), (Sample.claude, Sample.claudeLive)])
        #expect(result.text == "Keep going on Claude Code")
        #expect(result.detail == "Personal's 5h limit is used up.")
        let only = try await headline([(Sample.personal, full)])
        #expect(only.text == "Slow down")
        #expect(only.detail == "Personal's 5h limit is used up.")
        let row = try await rows([(Sample.personal, full)])[0]
        #expect(RowVerdict(row, now: fixedNow).spoken == "5h limit used up")
        #expect(RowNote(row, isPolling: false) == nil)
    }

    @Test func slowDownNamesTheFirstReset() async throws {
        let result = try await headline([(Sample.codex, Sample.codexOver)])
        #expect(result.text == "Slow down")
        #expect(result.detail == "Codex resets Sat.")
    }

    @Test func oldNumbersAreNeverRecommended() async throws {
        let result = try await headline([(Sample.personal, Sample.personalCached)])
        #expect(result.text == "No live reading")
        #expect(result.pace == nil)
        #expect(result.detail == "Personal's reading is 16h old.")
    }

    private static let ages: [(Double, String)] = [
        (29, "under 1m"), (31, "1m"), (1_200, "20m"), (3_560, "59m"), (3_580, "1h"),
        (57_300, "16h"), (170_640, "47h"), (171_360, "2d"), (777_600, "9d"),
    ]

    @Test(arguments: ages)
    func anOldReadingSaysItsAge(seconds: Double, age: String) async throws {
        #expect(Format.age(of: fixedNow.addingTimeInterval(-seconds), now: fixedNow) == age)
        let row = try await staleRow(readSecondsAgo: seconds)
        let verdict = RowVerdict(row, now: fixedNow)
        #expect(verdict.figure == "Stale" && verdict.words == "· \(age) old" && verdict.isMuted)
        #expect(verdict.spoken == "stale, \(age) old")
        #expect(Headline(rows: [row], blockingError: nil, hasConfig: true, now: fixedNow).detail
            == "Personal's reading is \(age) old.")
    }

    private static let unusableTimes: [Double?] = [nil, -120]

    @Test(arguments: unusableTimes)
    func anOldReadingWithoutAUsableTimeGivesNoAge(seconds: Double?) async throws {
        let row = try await staleRow(readSecondsAgo: seconds)
        let verdict = RowVerdict(row, now: fixedNow)
        #expect(verdict.figure == "Stale" && verdict.words.isEmpty)
        #expect(verdict.spoken == "stale")
        #expect(Headline(rows: [row], blockingError: nil, hasConfig: true, now: fixedNow).detail
            == "Personal's reading is old.")
    }

    @Test func aRateLimitSaysWhenItTriesAgain() async throws {
        let row = try await rows([(Sample.codex, Sample.codexLimited)])[0]
        let note = RowNote(row, isPolling: false)
        #expect(note?.text == "Usage check paused · next try 5:25 pm")
        #expect(note?.action == nil)
        #expect(RowVerdict(row, now: fixedNow).spoken == "stale, 15m old")
        #expect(Headline(rows: [row], blockingError: nil, hasConfig: true, now: fixedNow).detail
            == "Codex's usage check is paused.")
        var unknown = Sample.codexLimited
        unknown.problem?.retryAt = nil
        let bare = try await rows([(Sample.codex, unknown)])[0]
        #expect(RowNote(bare, isPolling: false)?.text == "Usage check paused")
    }

    @Test func onlyARowThatAskingAgainCanFixOffersRetry() async throws {
        let all = try await rows([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexOver),
            (Sample.personal, Sample.personalCached), (Sample.work, Sample.personalSignedOut)])
        let notes = all.map { RowNote($0, isPolling: false) }
        #expect(notes[0] == nil)
        #expect(notes[1]?.text == "Out ~Tue at this rate · 53% a day" && notes[1]?.action == nil)
        #expect(notes[2]?.text == "Could not refresh" && notes[2]?.action == .retry)
        #expect(notes[3]?.text == "Sign in again to read it" && notes[3]?.action == .fixInSettings)
        #expect(RowVerdict(all[3], now: fixedNow).words == "Signed out")
        #expect(RowNote(all[2], isPolling: true)?.text == "Retrying…")
    }

    @Test func the5hFigureIsNamedForItsKind() async throws {
        let session = Sample.live(.tight, left: 40, .green, used: 35, resets: 80, near: Sample.session(85, .red))
        let slice = Sample.live(.tight, left: 24, .green, used: 26, day: 2, resets: 100, near: Sample.last5h(26, .red))
        let both = try await rows([(Sample.personal, session), (Sample.codex, slice)])
        #expect(both.map { $0.numbers?.usedFacts } == ["week 35% · 5h limit 85%", "week 26% · last 5h 26%"])
        #expect(both.map { RowNote($0, isPolling: false)?.text }
            == ["5h limit nearly full · 85% used", "Burning fast · 26% of the week in the last 5h"])
    }

    @Test func anOpenedRowRepeatsNoFigureOfItsClosedRow() async throws {
        let all = try await rows([
            (Sample.claude, Sample.claudeLive), (Sample.codex, Sample.codexOver),
            (Sample.personal, Sample.personalCached), (Sample.codexTeam, Sample.codexLimited)])
        let budget = (days: 4, perDay: 25.0)
        let facts = all.map { row in
            RowFact.facts(for: row, budget: budget, now: fixedNow).map { "\($0.name): \($0.value)" }
        }
        #expect(facts[0] == [
            "Today: Day 3 of 4 · 25% of the week a day",
            "Resets: Thu 24 Dec 8:00 pm", "Updated: 5:10 pm", "Terminal: agent-usage claude"])
        // Codex's warning line already gives its burn rate.
        #expect(facts[1] == [
            "Today: Day 2 of 4 · 25% of the week a day",
            "Resets: Sat 26 Dec 12:05 pm", "Updated: 5:10 pm", "Terminal: agent-usage codex"])
        #expect(facts[2] == [
            "Resets: Fri 25 Dec 10:59 am", "Updated: 1:15 am",
            "Cause: Timed out.", "Terminal: agent-usage personal"])
        #expect(facts[3] == [
            "Resets: Sat 26 Dec 12:05 pm", "Updated: 4:55 pm",
            "Terminal: agent-usage codex-team"])

        var calm = Sample.codexFine
        calm.burn = .init(pctPerDay: 12)
        let quiet = try await rows([(Sample.codex, calm)])[0]
        #expect(RowFact.facts(for: quiet, budget: budget, now: fixedNow).map(\.name)
            == ["Today", "Burn", "Resets", "Updated", "Terminal"])
        for row in all {
            let closed = [RowVerdict(row, now: fixedNow).figure, Format.percent(row.numbers?.week?.usedPct ?? 0),
                          Format.percent(row.numbers?.near?.usedPct ?? 0)]
            let opened = RowFact.facts(for: row, budget: budget, now: fixedNow).flatMap { $0.value.split(separator: " ").map(String.init) }
            #expect(!closed.contains { $0.hasSuffix("%") && opened.contains($0) }, "\(row.label)")
        }
    }

    @Test func aFailureSharedByEveryAccountIsSaidOnce() async throws {
        let failing = Sample.normal()
        failing.readings = [:]
        failing.usageError = CLIError(kind: .failed, message: "The usage check took too long.")
        let all = try await loadedStore(failing).rows
        let headline = Headline(rows: all, blockingError: nil, hasConfig: true, now: fixedNow)
        #expect(headline.text == "No live reading")
        #expect(headline.detail == "The usage check took too long.")
        #expect(all.allSatisfy { RowNote($0, isPolling: false, failureIsShared: true) == nil })

        // One account alone, or accounts that failed for different reasons, keep their own lines.
        let one = Array(all.prefix(1))
        #expect(Headline.sharedFailure(one) == nil)
        #expect(Headline(rows: one, blockingError: nil, hasConfig: true, now: fixedNow).detail
            == "Claude Code has no reading.")
        let note = RowNote(one[0], isPolling: false)
        #expect(note?.text == "The usage check took too long." && note?.action == .retry)
        var mixed = all
        mixed[1].state = .failed(message: "Another reason.")
        #expect(Headline.sharedFailure(mixed) == nil)
    }

    @Test func theSettingsFileIsCalledThat() {
        let broken = CLIError(kind: .config, message: "unknown key", line: 12)
        let headline = Headline(rows: [], blockingError: broken, hasConfig: false, now: fixedNow)
        #expect(headline.text == "Settings file cannot be read")
        #expect(headline.detail == "Line 12: unknown key.")
    }

    @Test func aNoticeIsTitledByWhatHappened() {
        let imported = Notice(stored: Notice.text("Work was not imported", because: "It uses another login."))
        #expect(imported == Notice(stored: "Work was not imported\nIt uses another login."))
        #expect(imported.title == "Work was not imported" && imported.detail == "It uses another login.")
        let short = Notice(stored: "The accounts saved by the old app could not be read.")
        #expect(short.title == "The accounts saved by the old app could not be read" && short.detail == nil)
        let long = String(repeating: "dropped key. ", count: 6)
        #expect(Notice(stored: long).title == "A note from agent-usage" && Notice(stored: long).detail == long)

        #expect(NoticeBanner.title([imported]) == "Work was not imported")
        #expect(NoticeBanner.text([imported]) == "It uses another login.")
        #expect(NoticeBanner.title([imported, short]) == "Work was not imported, and 1 more")
        #expect(NoticeBanner.text([imported, short])
            == "It uses another login.\nThe accounts saved by the old app could not be read")
    }

    @Test func theLegendPointsAtNumbersInThePreview() async throws {
        let normal = MenuBarLegend(MenuBarContent(rows: try await loadedStore(Sample.normal()).rows, mode: .all))
        #expect(normal.left == "33%" && normal.over == "\u{2212}5%")
        let six = try await loadedStore(Sample.cli([
            (Sample.work, Sample.live(.tight, left: 8, .yellow, used: 67, resets: 44.8)),
            (Sample.client, Sample.live(.over, left: -12, .red, used: 62, day: 2, resets: 100))])).rows
        let other = MenuBarLegend(MenuBarContent(rows: six, mode: .all))
        #expect(other.left == "8%" && other.over == "\u{2212}12%")
        let empty = MenuBarLegend(MenuBarContent(rows: [], mode: .all))
        #expect(empty.left == "33%" && empty.over == "\u{2212}5%")
        #expect(MenuBarMode.offPace.detail == "Every icon. A number only for accounts low on today's pace, or over it.")
    }

    @Test func theMenuBarShowsTodaysHeadroom() async throws {
        let rows = try await loadedStore(Sample.normal()).rows
        let all = MenuBarContent(rows: rows, mode: .all)
        #expect(all.accounts.map(\.number?.text) == ["33%", "\u{2212}5%", nil])
        #expect(all.accounts.map(\.number?.pace) == [.green, .red, nil])
        #expect(all.accounts[2].isStale && all.accounts[2].pace == nil && all.accounts[2].placeholder == nil)
        #expect(all.spoken == "Agent Usage, Claude Code 33% left today, Codex 5% over today, Personal stale")
        let offPace = MenuBarContent(rows: rows, mode: .offPace)
        #expect(offPace.accounts.map(\.number?.text) == [nil, "\u{2212}5%", nil])
        #expect(offPace.accounts[2].isStale)
        #expect(MenuBarContent(rows: rows, mode: .icons).accounts.allSatisfy { $0.number == nil })
        #expect(MenuBarContent(rows: [], mode: .all).label == "Agent Usage")
    }

    @Test func theMenuBarAgreesWithTheRows() async throws {
        for row in try await loadedStore(Sample.six()).rows {
            guard let left = row.live?.today?.leftPct else { continue }
            let number = MenuBarContent(rows: [row], mode: .all).accounts[0].number?.text
            #expect(number?.replacingOccurrences(of: "\u{2212}", with: "") == RowVerdict(row, now: fixedNow).figure)
            #expect(number?.hasPrefix("\u{2212}") == (left < 0))
        }
    }

    @Test func aUsedUpWeekOrSessionShowsZeroInRed() async throws {
        let week = Sample.live(.out, left: -25, .red, used: 100, resets: 30, near: Sample.last5h(9))
        let session = Sample.live(.out, left: 65, .surplus, used: 10, resets: 80, near: Sample.session(100, .red))
        let slice = Sample.live(.tight, left: 24, .green, used: 26, day: 2, resets: 100, near: Sample.last5h(26, .red))
        let content = MenuBarContent(
            rows: try await rows([(Sample.claude, week), (Sample.personal, session), (Sample.codex, slice)]),
            mode: .offPace)
        #expect(content.accounts.map(\.number) == [
            .init(text: "0%", pace: .red), .init(text: "0%", pace: .red), .init(text: "24%", pace: .yellow)])
        #expect(content.spoken == "Agent Usage, Claude Code 0% left, week used up, "
            + "Personal 0% left, 5h limit used up, Codex 24% left today")
    }

    @Test func noWordingSaysCached() async throws {
        let all = try await rows([
            (Sample.personal, Sample.personalCached), (Sample.codex, Sample.codexLimited),
            (Sample.claude, Sample.claudeLive)])
        var words = [
            Headline(rows: all, blockingError: nil, hasConfig: true, now: fixedNow).text,
            Headline(rows: all, blockingError: nil, hasConfig: true, now: fixedNow).detail ?? "",
            MenuBarContent(rows: all, mode: .all).spoken,
        ]
        for row in all {
            let verdict = RowVerdict(row, now: fixedNow)
            words += [verdict.figure, verdict.words, verdict.spoken, RowNote(row, isPolling: false)?.text ?? ""]
            words += RowFact.facts(for: row, budget: (days: 4, perDay: 25), now: fixedNow).flatMap { [$0.name, $0.value] }
        }
        #expect(!words.contains { $0.localizedCaseInsensitiveContains("cached") })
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
