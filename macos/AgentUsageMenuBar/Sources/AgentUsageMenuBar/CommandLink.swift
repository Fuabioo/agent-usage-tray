import Foundation

/// What `agent-usage` means in the owner's terminal, and the one link the app may make for it.
///
/// Homebrew links the command itself. The app only creates, repairs or removes its own link at
/// `~/.local/bin/agent-usage`, on a click, and never touches anything else it finds.
struct CommandLink {
    enum Status: Equatable {
        case checking
        /// `path` runs the CLI inside this app. `isOurs` when the app made that link.
        case linked(path: String, isOurs: Bool)
        case notOnPath
        /// The shell did not say what is on `PATH`, and the app has made no link.
        case unknownPath
        /// The app's own link is in place, but its folder is not on `PATH`.
        case linkedOffPath
        /// A link whose target is gone. Only the app's own can be repaired here.
        case broken(path: String, isOurs: Bool)
        /// Something else answers to the name.
        case shadowed(path: String)
        /// The app has no CLI beside it to link to.
        case unavailable
    }

    static let command = "agent-usage"

    /// The CLI inside this app; nil when the app runs outside a bundle.
    var bundledCLI: URL?
    var home: URL
    /// Remembers the target of the link the app made, which is how it recognizes its own later.
    var defaults: UserDefaults

    init(bundledCLI: URL? = CommandLink.cliInBundle(),
         home: URL = FileManager.default.homeDirectoryForCurrentUser, defaults: UserDefaults) {
        self.bundledCLI = bundledCLI
        self.home = home
        self.defaults = defaults
    }

    static func cliInBundle() -> URL? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(command)
    }

    var ownLink: URL { home.appendingPathComponent(".local/bin/\(Self.command)") }

    /// Judge the folders of `PATH` in order, the way a shell would. nil when they are not known.
    func status(path: [String]?) -> Status {
        let files = FileManager.default
        guard let bundledCLI, files.isExecutableFile(atPath: bundledCLI.path) else { return .unavailable }
        let target = bundledCLI.resolvingSymlinksInPath().path

        var broken: String?
        for folder in path ?? [] where folder.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: folder).appendingPathComponent(Self.command)
            if files.isExecutableFile(atPath: candidate.path) {
                return candidate.resolvingSymlinksInPath().path == target
                    ? .linked(path: candidate.path, isOurs: isOwnLink(candidate))
                    : .shadowed(path: candidate.path)
            }
            if broken == nil, destination(of: candidate) != nil { broken = candidate.path }
        }
        if let broken { return .broken(path: broken, isOurs: isOwnLink(URL(fileURLWithPath: broken))) }
        if isOwnLink(ownLink) {
            return ownLink.resolvingSymlinksInPath().path == target
                ? .linkedOffPath : .broken(path: ownLink.path, isOurs: true)
        }
        return path == nil ? .unknownPath : .notOnPath
    }

    /// Make the link, or point the app's own link at this copy of the app.
    func install() throws {
        guard let bundledCLI else { return }
        let files = FileManager.default
        if isOwnLink(ownLink) { try files.removeItem(at: ownLink) }
        try files.createDirectory(at: ownLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Fails when anything is already there, which is what keeps other files safe.
        try files.createSymbolicLink(at: ownLink, withDestinationURL: bundledCLI)
        defaults.set(bundledCLI.path, forKey: AppSettings.Key.commandLinkTarget)
    }

    func remove() throws {
        guard isOwnLink(ownLink) else { return }
        try FileManager.default.removeItem(at: ownLink)
        defaults.removeObject(forKey: AppSettings.Key.commandLinkTarget)
    }

    private func destination(of link: URL) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }

    private func isOwnLink(_ link: URL) -> Bool {
        guard link.standardizedFileURL.path == ownLink.standardizedFileURL.path,
              let recorded = defaults.string(forKey: AppSettings.Key.commandLinkTarget) else { return false }
        return destination(of: link) == recorded
    }

    /// `PATH` as the owner's login shell sets it. An app opened from Finder does not inherit it, so
    /// the shell is asked; nil when it does not answer.
    static func shellPath(
        shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", timeout: TimeInterval = 5
    ) -> [String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        // `env` prints PATH the same way whatever the shell's own list syntax is.
        process.arguments = ["-l", "-i", "-c", "/usr/bin/env"]
        let output = Pipe()
        let text = Collected(output.fileHandleForReading)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // An interactive shell can ignore a polite request to stop.
        let watchdog = DispatchWorkItem { kill(process.processIdentifier, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        return String(decoding: text.finish(), as: UTF8.self).split(separator: "\n")
            .last { $0.hasPrefix("PATH=") }
            .map { $0.dropFirst("PATH=".count).split(separator: ":").map(String.init) }
    }
}

/// What a shell printed. A program that its profile left running can hold the pipe open for good, so
/// the end of the output is not waited for once the shell is gone.
private final class Collected {
    private let handle: FileHandle
    private let ended = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var data = Data()

    init(_ handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else {
                handle.readabilityHandler = nil
                self?.ended.signal()
                return
            }
            self.lock.lock()
            self.data.append(chunk)
            self.lock.unlock()
        }
    }

    func finish() -> Data {
        _ = ended.wait(timeout: .now() + 0.5)
        handle.readabilityHandler = nil
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// `CommandLink` for the General pane: the checks run off the main thread.
final class CommandLinkModel: ObservableObject {
    @Published private(set) var status: CommandLink.Status = .checking
    @Published private(set) var problem: String?

    private let link: CommandLink
    private let path: () -> [String]?

    init(link: CommandLink, path: @escaping () -> [String]? = { CommandLink.shellPath() }) {
        self.link = link
        self.path = path
    }

    func check() {
        DispatchQueue.global(qos: .userInitiated).async { [link, path, weak self] in
            let status = link.status(path: path())
            DispatchQueue.main.async { self?.status = status }
        }
    }

    func install() { perform(link.install) }
    func remove() { perform(link.remove) }

    private func perform(_ work: () throws -> Void) {
        problem = nil
        do {
            try work()
        } catch {
            problem = error.localizedDescription
        }
        check()
    }
}
