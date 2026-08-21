import ASDCore
import Foundation

/// A `ProcessRunning` that spawns nothing.
///
/// Records every invocation so tests can assert on the exact argv — the argv *is* the contract
/// with `git`, `tmux` and `claude`, and asserting on it is how that contract stays pinned.
public actor FakeProcessRunner: ProcessRunning {
    public struct Stub: Sendable {
        var matches: @Sendable (ProcessInvocation) -> Bool
        var outcome: Outcome
    }

    public enum Outcome: Sendable {
        case result(ProcessResult)
        case failure(ProcessRunnerError)
    }

    public private(set) var invocations: [ProcessInvocation] = []
    private var stubs: [Stub] = []
    private let fallback: Outcome

    /// Anything not explicitly stubbed comes back as "command not found", which is how a real
    /// shell would answer and keeps unstubbed calls loudly visible in test failures.
    public init(
        fallback: Outcome = .result(
            ProcessResult(exitCode: 127, standardError: "command not found")
        )
    ) {
        self.fallback = fallback
    }

    /// Matches on the executable's file name (`"tmux"`, not `"/opt/homebrew/bin/tmux"`) and,
    /// when given, on the arguments.
    public func stub(
        _ executableName: String,
        arguments: [String]? = nil,
        exitCode: Int32 = 0,
        output: String = "",
        error: String = ""
    ) {
        stub(executableName, arguments: arguments, outcome: .result(
            ProcessResult(exitCode: exitCode, standardOutput: output, standardError: error)
        ))
    }

    public func stub(
        _ executableName: String,
        arguments: [String]? = nil,
        outcome: Outcome
    ) {
        stubs.append(
            Stub(
                matches: { invocation in
                    guard (invocation.executablePath as NSString).lastPathComponent
                        == executableName
                    else { return false }
                    guard let arguments else { return true }
                    return invocation.arguments == arguments
                },
                outcome: outcome
            )
        )
    }

    public func stub(where matches: @escaping @Sendable (ProcessInvocation) -> Bool, outcome: Outcome) {
        stubs.append(Stub(matches: matches, outcome: outcome))
    }

    public func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        invocations.append(invocation)
        // Last stub wins, so a test can override a shared setup without unpicking it.
        let outcome = stubs.last { $0.matches(invocation) }?.outcome ?? fallback
        switch outcome {
        case .result(let result): return result
        case .failure(let error): throw error
        }
    }

    // MARK: - Assertions

    public func invocations(of executableName: String) -> [ProcessInvocation] {
        invocations.filter {
            ($0.executablePath as NSString).lastPathComponent == executableName
        }
    }

    /// Argv of every recorded call, as it would be typed in a shell. Handy for golden-file
    /// assertions on commands built out of many optional flags.
    public var commandLines: [String] {
        invocations.map { ([$0.executablePath] + $0.arguments).joined(separator: " ") }
    }
}

/// A `FileProbing` backed by a set of paths, for tests that must not touch the real filesystem.
public struct StubFileProbe: FileProbing {
    public var executables: Set<String>

    public init(executables: Set<String>) {
        self.executables = executables
    }

    public func isExecutableFile(atPath path: String) -> Bool {
        executables.contains(path)
    }
}
