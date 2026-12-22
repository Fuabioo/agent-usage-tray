import CryptoKit
import Foundation

// MARK: - CLI documents

/// `agent-usage --json`: every account, or the one that was named.
struct UsageReport: Codable, Equatable {
    var now: Date
    var workDays: Int
    var dailyBudget: Double
    var accounts: [Reading]
}

enum PaceColor: String, Codable {
    case surplus, green, yellow, red
}

/// Where a reading came from. A value this app does not know decodes as `missing`, so an unfamiliar
/// state can never be drawn as a live one.
enum Health: String, Codable {
    case live, cached, expired, missing

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Health(rawValue: raw) ?? .missing
    }
}

enum Verdict: String, Codable {
    case ok, tight, over, out, cached, error

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Verdict(rawValue: raw) ?? .error
    }
}

/// One account's entry in a `UsageReport`.
struct Reading: Codable, Equatable {
    struct Today: Codable, Equatable {
        var leftPct: Double
        var pace: PaceColor
        var day: Int
    }

    struct Week: Codable, Equatable {
        var usedPct: Double
        var resetsAt: Date?
    }

    struct Near: Codable, Equatable {
        /// `session` for a login with a session window, `last_5h` for the sampled stand-in.
        var kind: String
        var usedPct: Double
        var pace: PaceColor?
    }

    struct Burn: Codable, Equatable {
        var pctPerDay: Double?
        /// Present only when the week runs out before it resets.
        var outAt: Date?
    }

    struct Problem: Codable, Equatable {
        var kind: String
        var message: String?
        /// When the CLI asks the source again after a rate limit.
        var retryAt: Date?
    }

    var name: String
    var agent: String
    var label: String
    var verdict: Verdict
    var summary: String
    var health: Health
    var readAt: Date?
    var today: Today?
    var week: Week?
    var near: Near?
    var burn: Burn?
    var problem: Problem?
    /// The command that signs this account in, when its login is missing or refused.
    var signIn: String?

    /// The same numbers as an old reading: no pace, no today, no projection.
    func asCached() -> Reading {
        guard health == .live else { return self }
        var copy = self
        copy.health = .cached
        copy.verdict = .cached
        copy.today = nil
        copy.burn = nil
        copy.near?.pace = nil
        return copy
    }
}

/// `agent-usage config --json`.
struct ConfigDocument: Codable, Equatable {
    var path: String?
    var workDays: Int
    var accounts: [TrackedAccount]

    var location: String { path ?? "~/.config/agent-usage/config.json" }
}

/// An account as the config file lists it.
struct TrackedAccount: Codable, Equatable, Identifiable {
    var name: String
    var agent: String
    var dir: String?
    var label: String?

    /// What an account *is*: its agent and its login folder. Names can be changed or swapped, so
    /// readings and per-account preferences are filed under this and never under the name.
    var id: String { AccountIdentity.key(agent: agent, dir: dir) }

    var displayLabel: String {
        if let label, !label.isEmpty { return label }
        switch name {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        default: return name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    var agentLabel: String { AccountIdentity.agentLabel(agent) }

    /// The login folder written the way the owner would type it.
    var displayDir: String { Paths.abbreviate(AccountIdentity.folder(agent: agent, dir: dir)) }

    var glyph: AgentGlyph { AgentGlyph(agent: agent, dir: dir) }
}

enum AccountIdentity {
    static func key(agent: String, dir: String?) -> String {
        "\(agent)|\(folder(agent: agent, dir: dir))"
    }

    /// The absolute login folder; an account without one uses its agent's own.
    static func folder(agent: String, dir: String?) -> String {
        Paths.expand(dir.flatMap { $0.isEmpty ? nil : $0 } ?? "~/.\(agent)")
    }

    static func isDefaultFolder(agent: String, dir: String?) -> Bool {
        folder(agent: agent, dir: dir) == folder(agent: agent, dir: nil)
    }

    static func agentLabel(_ agent: String) -> String {
        switch agent {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        default: return agent.prefix(1).uppercased() + agent.dropFirst()
        }
    }

    /// The Keychain service Claude Code uses for a config folder: the bare name for `~/.claude`,
    /// otherwise that name plus the first 4 bytes of SHA-256 over the absolute path.
    static func keychainService(claudeFolder: String) -> String {
        let path = Paths.expand(claudeFolder)
        let base = "Claude Code-credentials"
        if path == Paths.expand("~/.claude") { return base }
        let suffix = SHA256.hash(data: Data(path.utf8)).prefix(4).map { String(format: "%02x", $0) }
        return "\(base)-\(suffix.joined())"
    }
}

/// `agent-usage add --json` with no name: logins on this machine that are not tracked.
struct FoundLogins: Codable, Equatable {
    var found: [FoundLogin]
}

struct FoundLogin: Codable, Equatable, Identifiable {
    var agent: String
    var dir: String
    var name: String?
    var signedIn: Bool

    var id: String { AccountIdentity.key(agent: agent, dir: dir) }
}

struct VersionDocument: Codable, Equatable {
    var version: String
    var commit: String?
}

/// `{"error": {…}}`, printed on stdout for every refusal under `--json`.
struct ErrorDocument: Codable, Equatable {
    struct Body: Codable, Equatable {
        var kind: String
        var message: String
        var path: String?
        var line: Int?
        var key: String?
    }

    var error: Body
}

extension JSONDecoder {
    /// Decoder for the CLI's snake_case keys and RFC 3339 timestamps, with or without fractions.
    static func agentUsage() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        decoder.dateDecodingStrategy = .custom { source in
            let container = try source.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = withFraction.date(from: text) ?? plain.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unrecognized date format: \(text)")
        }
        return decoder
    }
}

// MARK: - Paths

enum Paths {
    /// Absolute form of a path that may start with `~`, without trailing slashes, so it compares and
    /// hashes the same as the folder Claude Code sees.
    static func expand(_ path: String) -> String {
        var result = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if result == "~" { return NSHomeDirectory() }
        if result.hasPrefix("~/") { result = NSHomeDirectory() + result.dropFirst(1) }
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: - Formatting

/// Text for numbers and times. Clock times use the same 12-hour form the CLI prints, so the terminal
/// and the app never word one moment two ways.
enum Format {
    static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    static func clock(_ date: Date) -> String { string(date, "h:mm a") }
    static func day(_ date: Date) -> String { string(date, "EEE d MMM") }
    static func weekday(_ date: Date) -> String { string(date, "EEE") }
    static func moment(_ date: Date) -> String { string(date, "EEE d MMM h:mm a") }

    /// "5:10 pm" on the same day, "Sun 1:15 am" for an earlier one.
    static func readTime(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? clock(date) : string(date, "EEE h:mm a")
    }

    /// How old a reading is, in one unit: "under 1m", "20m", "16h", "3d". Nil for a time that has not
    /// come yet, which only a wrong clock produces.
    static func age(of date: Date, now: Date) -> String? {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 0 else { return nil }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under 1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = Int((seconds / 3_600).rounded())
        if hours < 48 { return "\(hours)h" }
        return "\(Int((seconds / 86_400).rounded()))d"
    }

    /// "resets Thu · 3d 2h", or "reset Thu" once it has passed, which only an old reading can show.
    static func reset(_ date: Date, now: Date) -> String {
        date > now ? "resets \(weekday(date)) · \(countdown(to: date, from: now))" : "reset \(weekday(date))"
    }

    /// "3d 2h", "2h 45m", "45m"; never less than "1m".
    static func countdown(to date: Date, from now: Date) -> String {
        let seconds = max(Int(date.timeIntervalSince(now)), 0)
        let days = seconds / 86_400
        let hours = seconds % 86_400 / 3_600
        let minutes = seconds % 3_600 / 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        return "\(max(minutes, 1))m"
    }

    private static func string(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
