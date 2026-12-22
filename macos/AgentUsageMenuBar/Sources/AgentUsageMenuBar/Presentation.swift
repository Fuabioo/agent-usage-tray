import Foundation

/// The words and verdicts drawn from a reading. No views here, so the rules can be tested alone.

extension Reading {
    /// Whether the near-term window blocks work: a full session, or a red near-term pace.
    var nearIsBlocking: Bool {
        guard let near else { return false }
        return near.pace == .red || near.usedPct >= 100
    }

    var weekIsUsedUp: Bool { (week?.usedPct ?? 0) >= 100 }

    /// Room for more work today, with the near-term window clear.
    var canKeepGoing: Bool {
        guard health == .live, let today else { return false }
        return today.leftPct > 0 && !nearIsBlocking && !weekIsUsedUp
            && (verdict == .ok || verdict == .tight)
    }

    /// The one color of an account: today's pace, raised when something else holds it back.
    var tone: PaceColor? {
        guard health == .live else { return nil }
        if verdict == .out || verdict == .over || weekIsUsedUp { return .red }
        guard let today else { return nil }
        if nearIsBlocking, today.pace == .green || today.pace == .surplus { return .yellow }
        return today.pace
    }

    var isOffPace: Bool {
        health == .live && (verdict == .tight || verdict == .over || verdict == .out)
    }

    /// The near-term figure is named for what it is a share of: a `session` is a limit of its own,
    /// `last_5h` is the part of the week used in the last 5 hours.
    var nearLabel: String? {
        switch near?.kind {
        case nil: return nil
        case "session": return "5h limit"
        case "last_5h": return "last 5h"
        case let other?: return other.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// A login with a 5-hour limit of its own has spent all of it.
    var sessionIsUsedUp: Bool { near?.kind == "session" && (near?.usedPct ?? 0) >= 100 }

    var isRateLimited: Bool { problem?.kind == "rate_limited" }

    /// "week 42% · last 5h 6%", "week 22% · 5h limit 20%"
    var usedFacts: String {
        var parts: [String] = []
        if let week { parts.append("week \(Format.percent(week.usedPct))") }
        if let near, let nearLabel { parts.append("\(nearLabel) \(Format.percent(near.usedPct))") }
        return parts.joined(separator: " · ")
    }

}

/// The figure on the right of a row: the part that is set large, and the words after it.
struct RowVerdict: Equatable {
    var figure: String
    var words: String
    var isMuted = false

    /// "33% left today", "stale, 16h old"
    var spoken: String {
        [figure, words.replacingOccurrences(of: "· ", with: "")]
            .filter { !$0.isEmpty }.joined(separator: figure == Self.stale ? ", " : " ").lowercased()
    }

    private static let stale = "Stale"

    init(_ row: AccountRow, now: Date = Date()) {
        switch row.state {
        case .loading: self.init(words: "Reading…")
        case .signedOut: self.init(words: "Signed out")
        case .failed: self.init(words: "No reading")
        case .cached(let reading):
            let age = reading.readAt.flatMap { Format.age(of: $0, now: now) }
            self.init(figure: Self.stale, words: age.map { "· \($0) old" } ?? "", isMuted: true)
        case .live(let reading): self.init(reading)
        }
    }

    private init(_ reading: Reading) {
        if reading.weekIsUsedUp {
            self.init(figure: "Week", words: "used up", isMuted: false)
        } else if reading.sessionIsUsedUp {
            self.init(figure: "5h limit", words: "used up", isMuted: false)
        } else if let left = reading.today?.leftPct {
            let points = Int(abs(left).rounded())
            self.init(figure: "\(points)%",
                      words: left < 0 && points > 0 ? "over today" : "left today", isMuted: false)
        } else {
            self.init(words: "No pace yet")
        }
    }

    private init(figure: String = "", words: String, isMuted: Bool = true) {
        self.figure = figure
        self.words = words
        self.isMuted = isMuted
    }
}

/// The single line under a row. An old reading outranks every warning, because the projection behind
/// a warning is as old as the reading. A used-up week or 5h limit has no line: the verdict says it.
struct RowNote: Equatable {
    enum Kind: Equatable { case warning, clock, lock, problem }
    enum Action: Equatable { case retry, fixInSettings }

    var kind: Kind
    var text: String
    /// Offered only where it can fix what the line reports.
    var action: Action?
    /// The line already gives the burn rate, so the opened row leaves it out.
    var saysBurnRate = false

    /// `failureIsShared` is set when the headline already gives the one reason every account failed
    /// for, so no row repeats it.
    init?(_ row: AccountRow, isPolling: Bool, failureIsShared: Bool = false) {
        switch row.state {
        case .loading:
            return nil
        case .signedOut:
            self.init(.lock, "Sign in again to read it", .fixInSettings)
        case .failed(let message):
            if failureIsShared { return nil }
            self.init(.problem, message, .retry)
        case .cached(let reading):
            if reading.isRateLimited {
                // Only the app's own question is held back; the account's limits are untouched.
                let retry = reading.problem?.retryAt.map { " · next try \(Format.clock($0))" } ?? ""
                self.init(.clock, "Usage check paused\(retry)", nil)
            } else {
                self.init(.clock, isPolling || row.isRefreshing ? "Retrying…" : "Could not refresh", .retry)
            }
        case .live(let reading):
            if reading.weekIsUsedUp || reading.sessionIsUsedUp {
                return nil
            } else if let near = reading.near, near.pace == .red {
                self.init(.warning, near.kind == "session"
                    ? "5h limit nearly full · \(Format.percent(near.usedPct)) used"
                    : "Burning fast · \(Format.percent(near.usedPct)) of the week in the last 5h", nil)
            } else if let out = reading.burn?.outAt {
                let rate = reading.burn?.pctPerDay.map { " · \(Format.percent($0)) a day" } ?? ""
                self.init(.warning, "Out ~\(Format.weekday(out)) at this rate\(rate)", nil)
                saysBurnRate = !rate.isEmpty
            } else {
                return nil
            }
        }
    }

    private init(_ kind: Kind, _ text: String, _ action: Action?) {
        self.kind = kind
        self.text = text
        self.action = action
    }
}

/// What an opened row adds to its closed one: no figure the closed row already shows.
struct RowFact: Equatable {
    var name: String
    var value: String
    var isCommand = false

    static func facts(
        for row: AccountRow, budget: (days: Int, perDay: Double), now: Date
    ) -> [RowFact] {
        guard let reading = row.numbers else { return [] }
        var facts: [RowFact] = []
        if let today = reading.today {
            facts.append(RowFact(
                name: "Today",
                value: "Day \(today.day) of \(budget.days) · \(Format.percent(budget.perDay)) of the week a day"))
        }
        if let rate = reading.burn?.pctPerDay, RowNote(row, isPolling: false)?.saysBurnRate != true {
            facts.append(RowFact(name: "Burn", value: "\(Format.percent(rate)) of the week a day"))
        }
        if let reset = reading.week?.resetsAt {
            facts.append(RowFact(name: "Resets", value: Format.moment(reset)))
        }
        if let readAt = reading.readAt {
            facts.append(RowFact(name: "Updated", value: Format.readTime(readAt, now: now)))
        }
        if row.live == nil, !reading.isRateLimited, let cause = reading.problem?.message, !cause.isEmpty {
            facts.append(RowFact(name: "Cause", value: cause))
        }
        facts.append(RowFact(name: "Terminal", value: "agent-usage \(row.account.name)", isCommand: true))
        return facts
    }
}

/// The popover's answer to "can I keep going, and with which account?".
struct Headline: Equatable {
    var text: String
    /// The line under it, one sentence per thing worth knowing.
    var sentences: [String] = []
    /// Color of the dot; nil draws no dot.
    var pace: PaceColor?

    var detail: String? { sentences.isEmpty ? nil : sentences.joined(separator: " ") }

    /// The detail with short sentences held together, so a line breaks between two of them where
    /// it can. A sentence too long for one line still breaks at its spaces.
    var wrappingDetail: String? {
        guard !sentences.isEmpty else { return nil }
        return sentences
            .map { $0.count <= 36 ? $0.replacingOccurrences(of: " ", with: "\u{00A0}") : $0 }
            .joined(separator: " ")
    }

    init(rows: [AccountRow], blockingError: CLIError?, hasConfig: Bool, now: Date) {
        if let blockingError {
            text = blockingError.kind == .config ? "Settings file cannot be read" : "Agent Usage cannot run"
            sentences = [blockingError.sentence]
            return
        }
        guard hasConfig else {
            text = "Reading accounts…"
            return
        }
        guard !rows.isEmpty else {
            text = "No accounts yet"
            return
        }
        if rows.allSatisfy({ $0.state == .loading }) {
            text = "Reading \(rows.count) account\(rows.count == 1 ? "" : "s")…"
            return
        }

        let live = rows.compactMap { row in row.live.map { (row: row, reading: $0) } }
        // On a tie `max(by:)` keeps the first, which is the owner's order.
        let best = live.filter { $0.reading.canKeepGoing }.max {
            ($0.reading.today?.leftPct ?? 0) < ($1.reading.today?.leftPct ?? 0)
        }
        if let best {
            text = "Keep going on \(best.row.label)"
            pace = best.reading.tone
            sentences = rows.filter { $0.id != best.row.id }
                .compactMap { Self.exception($0, now: now) }.map { $0 + "." }
        } else if live.isEmpty {
            text = "No live reading"
            sentences = Self.sharedFailure(rows).map { [$0.hasSuffix(".") ? $0 : $0 + "."] }
                ?? rows.compactMap { Self.exception($0, now: now) }.map { $0 + "." }
        } else {
            text = "Slow down"
            pace = .red
            sentences = Self.firstReset(live.map { ($0.row, $0.reading) }).map { [$0] } ?? []
        }
    }

    /// The one reason several accounts have no reading for, which is then said once.
    static func sharedFailure(_ rows: [AccountRow]) -> String? {
        guard rows.count > 1, case .failed(let message) = rows[0].state,
              rows.allSatisfy({ $0.state == .failed(message: message) }) else { return nil }
        return message
    }

    /// Why an account is not simply fine; nil when it is, or when its first reading is on the way.
    private static func exception(_ row: AccountRow, now: Date) -> String? {
        let name = row.label
        switch row.state {
        case .loading: return nil
        case .signedOut: return "\(name) is signed out"
        case .failed: return "\(name) has no reading"
        case .cached(let reading):
            if reading.isRateLimited { return "\(name)'s usage check is paused" }
            guard let age = reading.readAt.flatMap({ Format.age(of: $0, now: now) }) else {
                return "\(name)'s reading is old"
            }
            return "\(name)'s reading is \(age) old"
        case .live(let reading):
            switch reading.verdict {
            case .out:
                return reading.sessionIsUsedUp ? nearTrouble(name, reading) : "\(name) is used up"
            case .over:
                return today(name, reading)
            case .tight:
                return nearTrouble(name, reading) ?? today(name, reading)
            case .ok, .cached, .error: return nil
            }
        }
    }

    /// Today's headroom in words: "Work has 8% left today", "Codex is 5% over today's pace".
    private static func today(_ name: String, _ reading: Reading) -> String? {
        guard let left = reading.today?.leftPct else { return nil }
        let points = Int(abs(left).rounded())
        if points == 0 { return "\(name) has nothing left today" }
        return left < 0 ? "\(name) is \(points)% over today's pace" : "\(name) has \(points)% left today"
    }

    /// What a blocking 5h figure means for its kind; nil when it does not block.
    private static func nearTrouble(_ name: String, _ reading: Reading) -> String? {
        guard reading.nearIsBlocking, let near = reading.near else { return nil }
        guard near.kind == "session" else {
            return "\(name) used \(Format.percent(near.usedPct)) of its week in the last 5h"
        }
        return "\(name)'s 5h limit is \(near.usedPct >= 100 ? "used up" : "nearly full")"
    }

    /// The first weekly reset among the accounts their week holds back. When only 5h figures are in
    /// the way, no weekly reset would help, so the line names that one instead.
    private static func firstReset(_ live: [(row: AccountRow, reading: Reading)]) -> String? {
        let held = live.filter { $0.reading.weekIsUsedUp || ($0.reading.today?.leftPct ?? 0) <= 0 }
        let first = held
            .compactMap { item in item.reading.week?.resetsAt.map { (item.row.label, $0) } }
            .min { $0.1 < $1.1 }
        if held.count < live.count,
           let trouble = live.lazy.compactMap({ nearTrouble($0.row.label, $0.reading) }).first {
            return trouble + "."
        }
        return first.map { "\($0.0) resets \(Format.weekday($0.1))." }
    }
}
