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

    var nearLabel: String? {
        switch near?.kind {
        case nil: return nil
        case "session": return "session"
        case "last_5h": return "last 5h"
        case let other?: return other.replacingOccurrences(of: "_", with: " ")
        }
    }

    var isRateLimited: Bool { problem?.kind == "rate_limited" }

    /// "week 42% · last 5h 6%"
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

    /// "33% left today", "cached"
    var spoken: String { [figure, words].filter { !$0.isEmpty }.joined(separator: " ").lowercased() }

    init(_ row: AccountRow) {
        switch row.state {
        case .loading: self.init(words: "Reading…")
        case .signedOut: self.init(words: "Signed out")
        case .failed: self.init(words: "No reading")
        case .cached: self.init(figure: "Cached", words: "", isMuted: true)
        case .live(let reading): self.init(reading)
        }
    }

    private init(_ reading: Reading) {
        if reading.weekIsUsedUp {
            self.init(figure: "Week", words: "used up", isMuted: false)
        } else if reading.near?.kind == "session", (reading.near?.usedPct ?? 0) >= 100 {
            self.init(figure: "Session", words: "full", isMuted: false)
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

/// The single line under a row. A cached reading outranks every warning, because the projection
/// behind a warning is as old as the reading.
struct RowNote: Equatable {
    enum Kind: Equatable { case warning, clock, lock, problem }
    enum Action: Equatable { case refresh, fixInSettings }

    var kind: Kind
    var text: String
    var action: Action?

    init?(_ row: AccountRow, now: Date, isPolling: Bool) {
        switch row.state {
        case .loading:
            return nil
        case .signedOut:
            self.init(.lock, "Signed out · no reading shown", .fixInSettings)
        case .failed(let message):
            self.init(.problem, message, .refresh)
        case .cached(let reading):
            let readTime = reading.readAt.map { Format.readTime($0, now: now) }
            if reading.isRateLimited {
                var parts = ["Rate limited"]
                if let readTime { parts.append("cached \(readTime)") }
                if let retry = reading.problem?.retryAt { parts.append("next try \(Format.clock(retry))") }
                self.init(.clock, parts.joined(separator: " · "), nil)
            } else {
                let outcome = isPolling || row.isRefreshing ? "Refreshing…" : "Could not refresh."
                self.init(.clock, readTime.map { "Read \($0). \(outcome)" } ?? outcome, .refresh)
            }
        case .live(let reading):
            if let near = reading.near, near.usedPct >= 100 {
                self.init(.warning, "The \(reading.nearLabel ?? "session") window is full", nil)
            } else if let near = reading.near, near.pace == .red {
                self.init(.warning, near.kind == "session"
                    ? "Session nearly full · \(Format.percent(near.usedPct)) used"
                    : "Burning fast · \(Format.percent(near.usedPct)) of the week in 5h", nil)
            } else if let out = reading.burn?.outAt {
                let rate = reading.burn?.pctPerDay.map { " · \(Format.percent($0)) a day" } ?? ""
                self.init(.warning, "Out ~\(Format.weekday(out)) at this rate\(rate)", nil)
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

/// The popover's answer to "can I keep going, and with which account?".
struct Headline: Equatable {
    var text: String
    var detail: String?
    /// Color of the dot; nil draws no dot.
    var pace: PaceColor?

    init(rows: [AccountRow], blockingError: CLIError?, hasConfig: Bool) {
        if let blockingError {
            text = blockingError.kind == .config ? "Config file cannot be read" : "Agent Usage cannot run"
            detail = blockingError.sentence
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
            detail = Self.sentence(rows.filter { $0.id != best.row.id }.compactMap(Self.exception))
        } else if live.isEmpty {
            text = "No live reading"
            detail = Self.sentence(rows.compactMap(Self.exception))
        } else {
            text = "Slow down"
            pace = .red
            detail = Self.firstReset(live.map { ($0.row, $0.reading) })
        }
    }

    private static func sentence(_ parts: [String]) -> String? {
        parts.isEmpty ? nil : parts.map { $0 + "." }.joined(separator: " ")
    }

    /// Why an account is not simply fine; nil when it is, or when its first reading is on the way.
    private static func exception(_ row: AccountRow) -> String? {
        switch row.state {
        case .loading: return nil
        case .signedOut: return "\(row.label) is signed out"
        case .failed: return "\(row.label) has no reading"
        case .cached(let reading):
            return "\(row.label) is \(reading.isRateLimited ? "rate limited" : "cached")"
        case .live(let reading):
            switch reading.verdict {
            case .out: return "\(row.label) is used up"
            case .over: return "\(row.label) is over"
            case .tight: return "\(row.label) is tight"
            case .ok, .cached, .error: return nil
            }
        }
    }

    /// The first weekly reset among the accounts their week holds back. When only near-term windows
    /// are in the way, no weekly reset would help, so the line names that window instead.
    private static func firstReset(_ live: [(row: AccountRow, reading: Reading)]) -> String? {
        let held = live.filter { $0.reading.weekIsUsedUp || ($0.reading.today?.leftPct ?? 0) <= 0 }
        let first = held
            .compactMap { item in item.reading.week?.resetsAt.map { (item.row.label, $0) } }
            .min { $0.1 < $1.1 }
        if held.count < live.count, let near = live.first(where: { $0.reading.nearIsBlocking }) {
            guard let window = near.reading.near, window.kind == "session" else {
                return "\(near.row.label) is burning fast."
            }
            return "\(near.row.label)'s session is \(window.usedPct >= 100 ? "full" : "nearly full")."
        }
        return first.map { "\($0.0) resets \(Format.weekday($0.1))." }
    }
}
