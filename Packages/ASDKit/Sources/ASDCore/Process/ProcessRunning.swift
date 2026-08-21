import Foundation

/// A single external command to execute.
///
/// Every external binary the app touches — `git`, `tmux`, `claude`, `brew` — goes through this
/// type, so tests can assert on the exact argv without spawning anything.
public struct ProcessInvocation: Sendable, Equatable {
    /// Absolute path to the executable. Resolve names through `ExecutableLocator` first:
    /// a GUI app does not inherit the user's shell `PATH`.
    public var executablePath: String
    public var arguments: [String]
    public var workingDirectory: String?
    /// Added on top of the inherited environment.
    public var environment: [String: String]

    public init(
        executablePath: String,
        arguments: [String] = [],
        workingDirectory: String? = nil,
        environment: [String: String] = [:]
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
    }
}

public struct ProcessResult: Sendable, Equatable {
    public var exitCode: Int32
    public var standardOutput: String
    public var standardError: String

    public init(exitCode: Int32, standardOutput: String = "", standardError: String = "") {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }

    public var isSuccess: Bool { exitCode == 0 }

    /// Output with surrounding whitespace removed — what almost every caller actually wants.
    public var trimmedOutput: String {
        standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum ProcessRunnerError: Error, Equatable {
    case launchFailed(executablePath: String, reason: String)
    case timedOut(after: Duration)
}

/// Runs a command to completion and collects its output.
///
/// Long-lived interactive processes are not this protocol's job — those belong to `SessionHost`.
public protocol ProcessRunning: Sendable {
    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult
}
