import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

/// Runs the ladder against real processes.
///
/// The hermetic tests prove the escalation logic; these prove the signals are the ones the OS
/// actually delivers, and that a process which traps SIGINT really does survive it.
@Suite("KillLadder against real processes", .tags(.contract))
struct KillLadderContractTests {

    /// A shell that stays alive until signalled, optionally ignoring the polite ones.
    ///
    /// Waits until the shell has actually installed its traps before returning. Without that the
    /// ladder's first signal can arrive during start-up, while the default disposition is still
    /// in force, and a process meant to ignore SIGINT dies from it — which looks exactly like the
    /// ladder failing to escalate.
    private func spawn(trapping signals: [Int32] = []) async throws -> Process {
        let readyPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-ladder-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: readyPath) }

        let traps = signals.map { "trap '' \($0);" }.joined(separator: " ")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "\(traps) : > \(readyPath); while true; do sleep 0.05; done",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        for _ in 0..<200 where !FileManager.default.fileExists(atPath: readyPath) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return process
    }

    private var ladder: KillLadder {
        // Real waits, so the graces are short enough to keep the suite quick.
        KillLadder(
            steps: [
                .init(signal: .interrupt, grace: .milliseconds(400)),
                .init(signal: .terminate, grace: .milliseconds(400)),
                .init(signal: .kill, grace: .milliseconds(400)),
            ],
            pollInterval: .milliseconds(25)
        )
    }

    private func liveness(_ pid: Int32) -> @Sendable () async -> Bool {
        { SystemSignalSender().isRunning(pid: pid) }
    }

    /// `sleep` with nothing trapped: the default disposition, which SIGINT ends.
    ///
    /// Deliberately not a shell here — a non-interactive `sh` blocked waiting on a child handles
    /// SIGINT in its own way, and that is a detail of `/bin/sh`, not something worth pinning.
    private func spawnPlain() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    @Test("an ordinary process stops at SIGINT")
    func ordinaryProcessStopsAtInterrupt() async throws {
        let process = try spawnPlain()
        defer { if process.isRunning { process.terminate() } }

        let outcome = await ladder.stop(pid: process.processIdentifier,
                                        isAlive: liveness(process.processIdentifier))

        #expect(outcome.sent == [.interrupt])
        #expect(outcome.stopped)
        #expect(outcome.wasGraceful)
    }

    // The case the ladder exists for: an agent busy in a turn that does not take the hint.
    @Test("a process that ignores SIGINT is escalated to SIGTERM")
    func ignoringInterruptEscalates() async throws {
        let process = try await spawn(trapping: [2])
        defer { if process.isRunning { process.terminate() } }

        let outcome = await ladder.stop(pid: process.processIdentifier,
                                        isAlive: liveness(process.processIdentifier))

        #expect(outcome.sent == [.interrupt, .terminate])
        #expect(outcome.stopped)
    }

    // SIGKILL cannot be trapped, which is exactly why it is the last resort and not the first.
    @Test("a process that ignores both polite signals is killed")
    func ignoringBothIsKilled() async throws {
        let process = try await spawn(trapping: [2, 15])
        defer { if process.isRunning { process.terminate() } }

        let outcome = await ladder.stop(pid: process.processIdentifier,
                                        isAlive: liveness(process.processIdentifier))

        #expect(outcome.sent == [.interrupt, .terminate, .kill])
        #expect(outcome.stopped)
        #expect(!outcome.wasGraceful)
    }

    @Test("signalling a process that has already exited is harmless")
    func alreadyExited() async throws {
        let process = try spawnPlain()
        process.terminate()
        process.waitUntilExit()

        let outcome = await ladder.stop(pid: process.processIdentifier,
                                        isAlive: liveness(process.processIdentifier))

        #expect(outcome.sent.isEmpty)
        #expect(outcome.stopped)
    }

    @Test("the liveness probe agrees with reality")
    func livenessProbeIsAccurate() async throws {
        let sender = SystemSignalSender()
        let process = try spawnPlain()

        #expect(sender.isRunning(pid: process.processIdentifier))

        process.terminate()
        process.waitUntilExit()
        // The OS keeps the entry until reaped; give it a moment to settle.
        try? await Task.sleep(for: .milliseconds(100))

        #expect(!sender.isRunning(pid: process.processIdentifier))
    }
}
