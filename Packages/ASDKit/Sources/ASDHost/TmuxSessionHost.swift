import ASDCore
import Foundation

/// `SessionHost` backed by tmux.
///
/// Everything tmux-specific is here: no argument, socket name or output format leaks past this
/// type. Sessions live on a private socket (`-L asd`) so the app neither disturbs nor is
/// disturbed by the user's own tmux.
public struct TmuxSessionHost: SessionHost {
    public let kind = "tmux"

    private let locator: ExecutableLocator
    private let runner: any ProcessRunning
    /// Overridable so contract tests can run against a throwaway server without ever touching
    /// the app's sessions or the user's.
    private let socketName: String

    public init(
        locator: ExecutableLocator = ExecutableLocator(),
        runner: any ProcessRunning = SystemProcessRunner(),
        socketName: String = TmuxCLI.socketName
    ) {
        self.locator = locator
        self.runner = runner
        self.socketName = socketName
    }

    public func isAvailable() async -> Bool {
        locator.locate(TmuxCLI.executableName) != nil
    }

    // MARK: - Spawning

    @discardableResult
    public func spawn(_ request: SpawnRequest) async throws -> HostSession {
        var arguments = [
            "new-session",
            "-d",
            "-s", request.reference,
            "-c", request.workingDirectory,
        ]
        // Sorted so the argv is deterministic — otherwise a golden-argv test depends on
        // dictionary ordering and fails at random.
        for key in request.environment.keys.sorted() {
            arguments += ["-e", "\(key)=\(request.environment[key]!)"]
        }
        arguments += request.command

        let result = try await run(arguments)
        guard result.isSuccess else {
            throw SessionHostError.spawnFailed(
                reference: request.reference,
                reason: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return try await session(reference: request.reference)
            ?? HostSession(reference: request.reference)
    }

    // MARK: - Listing

    public func list() async throws -> [HostSession] {
        let result = try await run(["list-sessions", "-F", Self.listFormat])

        guard result.isSuccess else {
            // No sessions means no server, which tmux reports as a failure. Treating that as an
            // error would make the reconciler declare every session dead on a quiet machine.
            if Self.isNoServerRunning(result.standardError) { return [] }
            throw SessionHostError.commandFailed(
                command: "list-sessions",
                exitCode: result.exitCode,
                message: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return result.standardOutput
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { Self.parseSession(String($0)) }
    }

    public func session(reference: String) async throws -> HostSession? {
        try await list().first { $0.reference == reference }
    }

    // MARK: - Attaching

    /// The client's features are declared in the same invocation, before the attach, because tmux
    /// reads them once when the client connects — see `TmuxCLI.clientTerminalFeatures` for what
    /// each one buys. The bare `;` is tmux's command separator, and has to reach it as its own
    /// argument.
    public func attachCommand(reference: String) -> ProcessInvocation {
        ProcessInvocation(
            executablePath: locator.locate(TmuxCLI.executableName) ?? TmuxCLI.executableName,
            arguments: socketArguments
                + TmuxCLI.declareClientFeaturesArguments
                + [";", "attach-session", "-t", reference],
            environment: ["TERM": TmuxCLI.clientTerminalType]
        )
    }

    // MARK: - Killing and capturing

    public func kill(reference: String) async throws {
        let result = try await run(["kill-session", "-t", reference])

        guard result.isSuccess else {
            // Already gone is the normal outcome of racing the reconciler, not a failure.
            if Self.isMissingSession(result.standardError)
                || Self.isNoServerRunning(result.standardError) {
                return
            }
            throw SessionHostError.commandFailed(
                command: "kill-session",
                exitCode: result.exitCode,
                message: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    public func capture(reference: String, lines: Int) async throws -> String {
        let result = try await run(["capture-pane", "-p", "-t", reference, "-S", "-\(lines)"])

        guard result.isSuccess else {
            if Self.isMissingSession(result.standardError) {
                throw SessionHostError.notFound(reference: reference)
            }
            throw SessionHostError.commandFailed(
                command: "capture-pane",
                exitCode: result.exitCode,
                message: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return result.standardOutput
    }

    // MARK: - Internals

    private var socketArguments: [String] { ["-L", socketName] }

    /// `#{pane_pid}` resolves against the session's active pane, which is where the agent runs.
    static let listFormat = "#{session_name}\t#{session_attached}\t#{session_created}\t#{pane_pid}"

    private func run(_ arguments: [String]) async throws -> ProcessResult {
        guard let tmux = locator.locate(TmuxCLI.executableName) else {
            throw SessionHostError.hostUnavailable(
                "tmux is not installed. Onboarding can install it."
            )
        }
        return try await runner.run(
            ProcessInvocation(executablePath: tmux, arguments: socketArguments + arguments)
        )
    }

    static func parseSession(_ line: String) -> HostSession? {
        let fields = line.components(separatedBy: "\t")
        guard fields.count >= 4, !fields[0].isEmpty else { return nil }

        return HostSession(
            reference: fields[0],
            isAttached: fields[1] == "1",
            createdAt: TimeInterval(fields[2]).map(Date.init(timeIntervalSince1970:)),
            processID: Int32(fields[3])
        )
    }

    static func isNoServerRunning(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        return text.contains("no server running") || text.contains("error connecting to")
    }

    static func isMissingSession(_ stderr: String) -> Bool {
        stderr.lowercased().contains("can't find session")
    }

    // MARK: - Naming

    /// `asd-<key>-<suffix>`.
    ///
    /// The prefix makes the app's sessions recognisable in a plain `tmux ls`; the suffix is what
    /// makes them unique, since one task legitimately has several sessions (spec §7).
    public static func sessionName(taskKey: String?, suffix: String) -> String {
        let sanitized = (taskKey ?? "")
            // tmux uses "." and ":" as its own addressing syntax and refuses them in names.
            .map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }
            .reduce(into: "") { result, character in
                if character == "-", result.hasSuffix("-") || result.isEmpty { return }
                result.append(character)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))

        guard !sanitized.isEmpty else { return "asd-\(suffix)" }

        // Long Jira summaries used as keys would otherwise produce unwieldy names.
        let budget = 64 - "asd-".count - suffix.count - 1
        let trimmed = sanitized.count > budget
            ? String(sanitized.prefix(budget)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
            : sanitized

        return trimmed.isEmpty ? "asd-\(suffix)" : "asd-\(trimmed)-\(suffix)"
    }
}
