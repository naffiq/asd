import ASDCore
import Foundation

/// A live host-side session: one detached shell running an agent.
///
/// Deliberately not a "session" in the app's sense. Spec §7: a session outlives its process, so
/// the database row and this are different things, and this one is always assumed stale (§2.3).
public struct HostSession: Sendable, Equatable {
    /// Opaque handle the host understands. For tmux, the session name.
    public var reference: String
    /// Whether a terminal is currently attached to it.
    public var isAttached: Bool
    public var createdAt: Date?
    /// The process running inside. Needed by the reconciler, which must check a pid together
    /// with its start time (spec §13.3).
    public var processID: Int32?

    public init(
        reference: String,
        isAttached: Bool = false,
        createdAt: Date? = nil,
        processID: Int32? = nil
    ) {
        self.reference = reference
        self.isAttached = isAttached
        self.createdAt = createdAt
        self.processID = processID
    }
}

public struct SpawnRequest: Sendable, Equatable {
    public var reference: String
    /// argv of the agent to run, already built by its adapter.
    public var command: [String]
    public var workingDirectory: String
    public var environment: [String: String]

    public init(
        reference: String,
        command: [String],
        workingDirectory: String,
        environment: [String: String] = [:]
    ) {
        self.reference = reference
        self.command = command
        self.workingDirectory = workingDirectory
        self.environment = environment
    }
}

public enum SessionHostError: Error, Equatable {
    /// The backing tool is missing. Onboarding is supposed to catch this first.
    case hostUnavailable(String)
    case spawnFailed(reference: String, reason: String)
    case commandFailed(command: String, exitCode: Int32, message: String)
    case notFound(reference: String)
}

/// The seam between the app and whatever keeps agent processes alive.
///
/// Spec §2.1: the UI never owns agent processes — this always sits in between. tmux is the only
/// implementation in v1, and nothing above this protocol may know that.
public protocol SessionHost: Sendable {
    /// Recorded in `session.host_kind`.
    var kind: String { get }

    /// Whether the backing tool is usable at all.
    func isAvailable() async -> Bool

    /// Starts a detached session. Returns once it exists, not once the agent is ready.
    @discardableResult
    func spawn(_ request: SpawnRequest) async throws -> HostSession

    /// Every live session. The truth the registry is reconciled against.
    func list() async throws -> [HostSession]

    func session(reference: String) async throws -> HostSession?

    /// What a terminal view should run to show this session. Never executed by the host itself:
    /// attaching is the UI's job, keeping the PTY in the terminal and out of here.
    ///
    /// The invocation carries the `TERM` the view has to report, because what the host may send
    /// down the PTY is decided from it.
    func attachCommand(reference: String) -> ProcessInvocation

    /// Ends the session and everything in it.
    func kill(reference: String) async throws

    /// Recent output, for a preview without attaching.
    func capture(reference: String, lines: Int) async throws -> String
}
