import Foundation

/// Runs commands with `Foundation.Process`.
public struct SystemProcessRunner: ProcessRunning {
    /// A command that has not finished by now is killed and reported as `.timedOut`. Every caller
    /// here is a short-lived query (`git rev-parse`, `tmux list-sessions`, `claude --version`);
    /// none of them should ever take this long, and hanging forever would freeze the UI.
    public var timeout: Duration

    public init(timeout: Duration = .seconds(30)) {
        self.timeout = timeout
    }

    public func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executablePath)
        process.arguments = invocation.arguments
        if let workingDirectory = invocation.workingDirectory {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }
        process.environment = ProcessInfo.processInfo.environment
            .merging(invocation.environment) { _, override in override }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        // Drain both pipes concurrently with the process running. Waiting for exit first would
        // deadlock as soon as a command writes more than one pipe buffer (~64 KB) of output.
        let outData = Task.detached { try? outPipe.fileHandleForReading.readToEnd() }
        let errData = Task.detached { try? errPipe.fileHandleForReading.readToEnd() }

        do {
            try process.run()
        } catch {
            outData.cancel()
            errData.cancel()
            throw ProcessRunnerError.launchFailed(
                executablePath: invocation.executablePath,
                reason: error.localizedDescription
            )
        }

        let timedOut = await Self.waitForExit(of: process, timeout: timeout)

        let standardOutput = String(decoding: await outData.value ?? Data(), as: UTF8.self)
        let standardError = String(decoding: await errData.value ?? Data(), as: UTF8.self)

        if timedOut { throw ProcessRunnerError.timedOut(after: timeout) }

        return ProcessResult(
            exitCode: process.terminationStatus,
            standardOutput: standardOutput,
            standardError: standardError
        )
    }

    /// Returns `true` if the process had to be killed because it outlived the timeout.
    private static func waitForExit(of process: Process, timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    // Racing `terminationHandler` against an already-exited process would drop the
                    // resumption, so check for that case before installing the handler.
                    let box = ResumeOnce(continuation)
                    process.terminationHandler = { _ in box.resume() }
                    if !process.isRunning { box.resume() }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return true
            }

            let first = await group.next() ?? false
            if first { process.terminate() }
            group.cancelAll()
            return first
        }
    }
}

/// `CheckedContinuation` must be resumed exactly once; this guards the two racing callers.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }
}
