import Foundation

/// Why a call to the CLI produced no usable document.
struct CLIError: Error, Equatable {
    enum Kind: Equatable {
        /// The CLI is not where the app expects it.
        case missing
        /// The config file cannot be used; nothing may be written until it is fixed.
        case config
        /// The CLI refused the request, for example a name that is taken.
        case refused
        /// It could not be run, timed out, or printed something unreadable.
        case failed
    }

    var kind: Kind
    var message: String
    /// The CLI's own word for the error, such as `no_login`.
    var reason: String?
    var path: String?
    var line: Int?

    /// "Line 3: unknown key "colour".", the wording of the config banner.
    var sentence: String {
        let end = message.hasSuffix(".") ? "" : "."
        return (line.map { "Line \($0): " } ?? "") + message + end
    }
}

/// Everything the app asks of `agent-usage`. Calls block, so they belong on a background queue.
protocol UsageCLI {
    func usage(fresh: Bool) throws -> UsageReport
    func usage(account: String) throws -> UsageReport
    func config() throws -> ConfigDocument
    func findLogins() throws -> [FoundLogin]
    func version() throws -> VersionDocument

    func add(name: String, dir: String, label: String?) throws
    func remove(name: String) throws
    func rename(from: String, to: String, label: String) throws
    func setOrder(_ names: [String]) throws
    func setWorkDays(_ days: Int) throws

    /// Text the CLI printed beside its document, such as what a config upgrade changed.
    var onNotice: ((String) -> Void)? { get set }
}

/// Runs the CLI as a child process and decodes the one JSON document it prints on stdout.
final class ProcessCLI: UsageCLI {
    var onNotice: ((String) -> Void)?

    private let executable: URL?
    private let environment: [String: String]?
    /// Longer than the CLI's own 30 s per account, so it only fires on a process that hangs.
    private let timeout: TimeInterval

    init(executable: URL? = ProcessCLI.bundledExecutable(), environment: [String: String]? = nil,
         timeout: TimeInterval = 180) {
        self.executable = executable
        self.environment = environment
        self.timeout = timeout
    }

    /// The CLI that ships beside the app's own executable. `$AGENT_USAGE_BIN` replaces it during
    /// development. There is no search of `PATH`: a different build must never answer quietly.
    static func bundledExecutable() -> URL? {
        if let override = ProcessInfo.processInfo.environment["AGENT_USAGE_BIN"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("agent-usage")
    }

    func usage(fresh: Bool) throws -> UsageReport {
        try run(["--json"] + (fresh ? ["--fresh"] : []))
    }

    func usage(account: String) throws -> UsageReport {
        try run([account, "--json", "--fresh"])
    }

    func config() throws -> ConfigDocument { try run(["config", "--json"]) }
    func findLogins() throws -> [FoundLogin] { try (run(["add", "--json"]) as FoundLogins).found }
    func version() throws -> VersionDocument { try run(["--version", "--json"]) }

    func add(name: String, dir: String, label: String?) throws {
        try change(["add"] + (label.map { ["--label=\($0)"] } ?? []), [name, dir])
    }

    func remove(name: String) throws { try change(["remove"], [name]) }

    func rename(from: String, to: String, label: String) throws {
        try change(["rename", "--label=\(label)"], [from, to])
    }

    func setOrder(_ names: [String]) throws {
        try change(["config"], ["order", names.joined(separator: ",")])
    }

    func setWorkDays(_ days: Int) throws { try change(["config"], ["work_days", String(days)]) }

    // MARK: - Running

    private struct Output {
        var status: Int32
        var stdout: Data
        var stderr: String
    }

    /// Run a command that changes the config. The CLI takes a leading dash for an option wherever it
    /// stands, and answers `--help` with success and no change, so such text never reaches it.
    private func change(_ command: [String], _ typed: [String]) throws {
        if let option = typed.first(where: { $0.hasPrefix("-") }) {
            throw CLIError(kind: .refused, message: "\"\(option)\" cannot start with a dash.")
        }
        let output = try launch(command + ["--json"] + typed)
        if let refusal = refusal(in: output) { throw refusal }
        guard output.status == 0 else { throw failure(output) }
    }

    /// Exit status 1 still carries a full document (an account without a reading), so stdout is
    /// decoded before the status is considered.
    private func run<Document: Decodable>(_ arguments: [String]) throws -> Document {
        let output = try launch(arguments)
        if let refusal = refusal(in: output) { throw refusal }
        do {
            return try JSONDecoder.agentUsage().decode(Document.self, from: output.stdout)
        } catch {
            throw failure(output)
        }
    }

    private func refusal(in output: Output) -> CLIError? {
        guard let body = try? JSONDecoder.agentUsage()
            .decode(ErrorDocument.self, from: output.stdout).error else { return nil }
        return CLIError(
            kind: body.kind == "config" ? .config : .refused,
            message: body.message, reason: body.kind, path: body.path, line: body.line)
    }

    private func failure(_ output: Output) -> CLIError {
        CLIError(kind: .failed, message: output.stderr.isEmpty
            ? "agent-usage gave no readable answer (exit \(output.status))." : output.stderr)
    }

    private func launch(_ arguments: [String]) throws -> Output {
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw CLIError(kind: .missing,
                           message: "The agent-usage command is missing from this app. Reinstall it.")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let stdout = Pipe(), stderr = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw CLIError(kind: .failed,
                           message: "agent-usage could not start: \(error.localizedDescription)")
        }

        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        // Both pipes are drained at once: a child that fills one while the app waits on the other
        // would never exit.
        var errorData = Data()
        let drained = DispatchGroup()
        DispatchQueue.global().async(group: drained) {
            errorData = stderr.fileHandleForReading.readDataToEndOfFile()
        }
        let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()
        watchdog.cancel()

        let note = (String(data: errorData, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationReason == .uncaughtSignal {
            throw CLIError(kind: .failed, message: "agent-usage did not answer in time.")
        }
        if process.terminationStatus == 0, !note.isEmpty { onNotice?(note) }
        return Output(status: process.terminationStatus, stdout: outputData, stderr: note)
    }
}
