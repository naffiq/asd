import ASDCore
import Foundation

/// How much the agent is allowed to do without asking.
///
/// Raw values are the CLI's own spelling. They are *not* the ones in spec §7 — the spec predates
/// the current CLI — so this enum is the single place that has to be corrected when they change.
public enum PermissionMode: String, Sendable, Codable, CaseIterable {
    /// Ask before every action.
    case manual
    /// Edits go through, everything else asks.
    case acceptEdits
    /// The CLI decides per action.
    case auto
    /// Never prompt; refuse instead of asking.
    case dontAsk
    /// Plan only, change nothing.
    case plan
    /// No permission checks at all.
    case bypassPermissions

    /// Parses a value stored on a workspace. Unknown values yield `nil` rather than a guess, and
    /// the flag is then simply not passed — the CLI's own default is a safer fallback than ours.
    public init?(stored: String?) {
        guard let stored, let mode = PermissionMode(rawValue: stored) else { return nil }
        self = mode
    }
}

public struct AgentLaunchRequest: Sendable, Equatable {
    /// The app's own session id, reused as the agent's when the CLI supports it.
    public var sessionID: String
    public var taskID: String?
    public var workingDirectory: String
    /// Markdown file built by the prompt builder. Nil until M6 fills it in.
    public var contextFilePath: String?
    public var permissionMode: PermissionMode?
    public var allowedTools: [String]
    /// Extra directories the agent may touch — a monorepo root above the worktree, say.
    public var additionalDirectories: [String]
    /// A first message. Present means the agent starts working the moment it launches; absent
    /// means it has the context and waits for the user.
    public var initialPrompt: String?

    public init(
        sessionID: String,
        taskID: String? = nil,
        workingDirectory: String,
        contextFilePath: String? = nil,
        permissionMode: PermissionMode? = nil,
        allowedTools: [String] = [],
        additionalDirectories: [String] = [],
        initialPrompt: String? = nil
    ) {
        self.sessionID = sessionID
        self.taskID = taskID
        self.workingDirectory = workingDirectory
        self.contextFilePath = contextFilePath
        self.permissionMode = permissionMode
        self.allowedTools = allowedTools
        self.additionalDirectories = additionalDirectories
        self.initialPrompt = initialPrompt
    }
}

public struct AgentResumeRequest: Sendable, Equatable {
    /// The agent's own session id, as recorded when it started.
    public var sessionID: String
    public var taskID: String?
    public var workingDirectory: String
    public var permissionMode: PermissionMode?

    public init(
        sessionID: String,
        taskID: String? = nil,
        workingDirectory: String,
        permissionMode: PermissionMode? = nil
    ) {
        self.sessionID = sessionID
        self.taskID = taskID
        self.workingDirectory = workingDirectory
        self.permissionMode = permissionMode
    }
}

/// A command ready to hand to a `SessionHost`.
public struct AgentCommand: Sendable, Equatable {
    public var executablePath: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(executablePath: String, arguments: [String], environment: [String: String] = [:]) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
    }

    /// What the host actually runs.
    public var argv: [String] { [executablePath] + arguments }
}

public enum AgentAdapterError: Error, Equatable {
    case notInstalled(String)
}

/// Everything specific to one CLI agent lives behind this.
///
/// Spec §14: nothing Claude-specific may reach Core, the UI or the schema, apart from the
/// `agent_kind` column. In v1 there is exactly one implementation.
public protocol AgentAdapter: Sendable {
    /// Recorded in `session.agent_kind`.
    var kind: String { get }

    func isAvailable() async -> Bool

    /// argv for a brand-new session.
    func launchCommand(_ request: AgentLaunchRequest) async throws -> AgentCommand

    /// argv to return to an existing one.
    func resumeCommand(_ request: AgentResumeRequest) async throws -> AgentCommand

    /// Whether the agent still has this conversation.
    ///
    /// Answering "no" up front turns a terminal that opens and instantly closes into a sentence
    /// the user can act on. Answering "yes" is never a promise — resuming may still fail.
    func hasStoredConversation(sessionID: String, workingDirectory: String) async -> Bool
}
