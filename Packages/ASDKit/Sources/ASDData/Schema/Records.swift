import ASDCore
import Foundation
import GRDB

// Records map 1:1 onto the tables in `Migrations.swift`. Column names stay snake_case in SQL and
// camelCase in Swift, spelled out in each `CodingKeys` so a rename cannot drift silently.

// MARK: - Workspace

/// A repository, or just a folder when `useWorktree` is false.
public struct Workspace: Codable, Identifiable, Sendable, Equatable,
                         FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workspace"

    public var id: String
    public var name: String
    public var repoPath: String
    public var isGit: Bool
    /// False means the agent works directly in `repoPath`, with no branch and no worktree.
    /// A legitimate setup for notes and config folders, not an error (spec §5).
    public var useWorktree: Bool
    public var defaultBranch: String
    public var worktreeRoot: String?
    public var branchTemplate: String?
    public var permissionMode: String?
    public var allowedTools: String?
    /// Run once after a worktree is created, e.g. `npm install`.
    public var setupCommand: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        repoPath: String,
        isGit: Bool = true,
        useWorktree: Bool = true,
        defaultBranch: String = "main",
        worktreeRoot: String? = nil,
        branchTemplate: String? = "feature/{key}",
        permissionMode: String? = nil,
        allowedTools: String? = nil,
        setupCommand: String? = nil,
        createdAt: Date = .storableNow
    ) {
        self.id = id
        self.name = name
        self.repoPath = repoPath
        self.isGit = isGit
        self.useWorktree = useWorktree
        self.defaultBranch = defaultBranch
        self.worktreeRoot = worktreeRoot
        self.branchTemplate = branchTemplate
        self.permissionMode = permissionMode
        self.allowedTools = allowedTools
        self.setupCommand = setupCommand
        self.createdAt = createdAt.truncatedToStorablePrecision
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case name
        case repoPath = "repo_path"
        case isGit = "is_git"
        case useWorktree = "use_worktree"
        case defaultBranch = "default_branch"
        case worktreeRoot = "worktree_root"
        case branchTemplate = "branch_template"
        case permissionMode = "permission_mode"
        case allowedTools = "allowed_tools"
        case setupCommand = "setup_command"
        case createdAt = "created_at"
    }
}

// MARK: - Board

public struct Board: Codable, Identifiable, Sendable, Equatable,
                     FetchableRecord, PersistableRecord {
    public static let databaseTableName = "board"

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case local
        case jiraMirror = "jira_mirror"
    }

    public var id: String
    public var title: String
    public var kind: Kind
    public var connectionId: String?
    public var jql: String?
    public var sourceHint: String?
    /// Where agents for this board's tasks open by default.
    public var defaultWorkspaceId: String?
    public var contextTemplate: String?
    /// This board's columns. Null means the defaults, so a board never has to be migrated when
    /// the default set changes.
    public var columns: [BoardColumn]?
    public var syncInterval: Int
    public var lastSyncedAt: Date?
    public var lastSyncError: String?
    public var position: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        kind: Kind = .local,
        connectionId: String? = nil,
        jql: String? = nil,
        sourceHint: String? = nil,
        defaultWorkspaceId: String? = nil,
        contextTemplate: String? = nil,
        columns: [BoardColumn]? = nil,
        syncInterval: Int = 300,
        lastSyncedAt: Date? = nil,
        lastSyncError: String? = nil,
        position: Int = 0,
        createdAt: Date = .storableNow
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.connectionId = connectionId
        self.jql = jql
        self.sourceHint = sourceHint
        self.defaultWorkspaceId = defaultWorkspaceId
        self.contextTemplate = contextTemplate
        self.columns = columns
        self.syncInterval = syncInterval
        self.lastSyncedAt = lastSyncedAt?.truncatedToStorablePrecision
        self.lastSyncError = lastSyncError
        self.position = position
        self.createdAt = createdAt.truncatedToStorablePrecision
    }

    /// Mirrored boards are read-only end to end: their tasks have no edit affordances at all
    /// (spec §9 — "buttons must be absent, not disabled").
    public var isReadOnly: Bool { kind == .jiraMirror }

    /// The Jira board this mirror was imported from, if any.
    ///
    /// Read back out of `source_hint` rather than kept in its own column: the hint is written
    /// once at import and is the only record of how the JQL was arrived at.
    public var importedJiraBoardID: Int? {
        guard let sourceHint, let data = sourceHint.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["kind"] as? String == "board"
        else { return nil }
        return (json["id"] as? Int) ?? (json["id"] as? String).flatMap(Int.init)
    }

    /// The columns to draw. An empty stored list would leave nowhere to put a card, so it falls
    /// back the same way a missing one does.
    public var effectiveColumns: [BoardColumn] {
        guard let columns, !columns.isEmpty else { return BoardColumn.defaults }
        return columns
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case title
        case kind
        case connectionId = "connection_id"
        case jql
        case sourceHint = "source_hint"
        case defaultWorkspaceId = "default_workspace_id"
        case contextTemplate = "context_template"
        case columns
        case syncInterval = "sync_interval"
        case lastSyncedAt = "last_synced_at"
        case lastSyncError = "last_sync_error"
        case position
        case createdAt = "created_at"
    }
}

// MARK: - Task

/// A task. Named `TaskItem` because `Task` is Swift Concurrency's, and this file would be a
/// minefield of `_Concurrency.Task` disambiguations otherwise. The table is still `task`.
public struct TaskItem: Codable, Identifiable, Sendable, Equatable,
                        FetchableRecord, PersistableRecord {
    public static let databaseTableName = "task"

    public enum Source: String, Codable, Sendable, CaseIterable {
        case local
        case jira
    }

    public var id: String
    public var source: Source
    public var connectionId: String?
    /// `PROJ-123`. Nil for local tasks.
    public var externalKey: String?
    public var externalUrl: String?
    public var title: String
    public var description: String?
    public var status: String?
    public var assignee: String?
    /// JSON array.
    public var labels: String?
    /// Raw source JSON, kept for the prompt builder.
    public var raw: String?
    public var workspaceId: String?
    public var workingDirOverride: String?
    public var updatedAt: Date?
    public var syncedAt: Date?
    /// Set when the task drops out of its board's JQL. Never deleted — sessions hang off it.
    public var missingSince: Date?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        source: Source = .local,
        connectionId: String? = nil,
        externalKey: String? = nil,
        externalUrl: String? = nil,
        title: String,
        description: String? = nil,
        status: String? = nil,
        assignee: String? = nil,
        labels: String? = nil,
        raw: String? = nil,
        workspaceId: String? = nil,
        workingDirOverride: String? = nil,
        updatedAt: Date? = nil,
        syncedAt: Date? = nil,
        missingSince: Date? = nil,
        createdAt: Date = .storableNow
    ) {
        self.id = id
        self.source = source
        self.connectionId = connectionId
        self.externalKey = externalKey
        self.externalUrl = externalUrl
        self.title = title
        self.description = description
        self.status = status
        self.assignee = assignee
        self.labels = labels
        self.raw = raw
        self.workspaceId = workspaceId
        self.workingDirOverride = workingDirOverride
        self.updatedAt = updatedAt?.truncatedToStorablePrecision
        self.syncedAt = syncedAt?.truncatedToStorablePrecision
        self.missingSince = missingSince?.truncatedToStorablePrecision
        self.createdAt = createdAt.truncatedToStorablePrecision
    }

    public var isReadOnly: Bool { source != .local }

    /// What the card shows as its identifier: the Jira key, or nothing for local tasks.
    public var displayKey: String? { externalKey }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case source
        case connectionId = "connection_id"
        case externalKey = "external_key"
        case externalUrl = "external_url"
        case title
        case description
        case status
        case assignee
        case labels
        case raw
        case workspaceId = "workspace_id"
        case workingDirOverride = "working_dir_override"
        case updatedAt = "updated_at"
        case syncedAt = "synced_at"
        case missingSince = "missing_since"
        case createdAt = "created_at"
    }
}

// MARK: - Board ↔ Task

/// One task can appear on several boards, so its position is per board.
public struct BoardTask: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "board_task"

    public var boardId: String
    public var taskId: String
    public var position: Int?

    public init(boardId: String, taskId: String, position: Int? = nil) {
        self.boardId = boardId
        self.taskId = taskId
        self.position = position
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case boardId = "board_id"
        case taskId = "task_id"
        case position
    }
}

// MARK: - Session

/// An agent session. Outlives the process that runs it (spec §7).
public struct Session: Codable, Identifiable, Sendable, Equatable,
                       FetchableRecord, PersistableRecord {
    public static let databaseTableName = "session"

    public var id: String
    public var agentKind: String
    public var taskId: String?
    public var workspaceId: String?
    /// Fixed at launch. Changing a task's workspace later never moves an existing session.
    public var worktreePath: String?
    public var branch: String?
    public var title: String?
    public var state: SessionState
    /// `tmux`, or nil once no host owns it any more.
    public var hostKind: String?
    /// The tmux session name.
    public var hostRef: String?
    public var pid: Int?
    /// Checked together with `pid`: a pid on its own gets reused and would make a dead session
    /// look alive (spec §13.3).
    public var pidStartedAt: Date?
    public var transcriptPath: String?
    /// How far the transcript has been read, for incremental cost parsing (spec §11).
    public var transcriptOffset: Int
    public var costUsd: Double
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheCreationTokens: Int
    public var cacheReadTokens: Int
    /// Last thing the agent said, so a card can show it without attaching.
    public var lastMessage: String?
    public var templateVersion: Int?
    public var origin: SessionOrigin
    public var parentSessionId: String?
    public var lastActivityAt: Date?
    public var startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int?

    public init(
        id: String = UUID().uuidString,
        agentKind: String = "claude_code",
        taskId: String? = nil,
        workspaceId: String? = nil,
        worktreePath: String? = nil,
        branch: String? = nil,
        title: String? = nil,
        state: SessionState = .starting,
        hostKind: String? = nil,
        hostRef: String? = nil,
        pid: Int? = nil,
        pidStartedAt: Date? = nil,
        transcriptPath: String? = nil,
        transcriptOffset: Int = 0,
        costUsd: Double = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        cacheReadTokens: Int = 0,
        lastMessage: String? = nil,
        templateVersion: Int? = nil,
        origin: SessionOrigin = .tracker,
        parentSessionId: String? = nil,
        lastActivityAt: Date? = nil,
        startedAt: Date = .storableNow,
        endedAt: Date? = nil,
        exitCode: Int? = nil
    ) {
        self.id = id
        self.agentKind = agentKind
        self.taskId = taskId
        self.workspaceId = workspaceId
        self.worktreePath = worktreePath
        self.branch = branch
        self.title = title
        self.state = state
        self.hostKind = hostKind
        self.hostRef = hostRef
        self.pid = pid
        self.pidStartedAt = pidStartedAt?.truncatedToStorablePrecision
        self.transcriptPath = transcriptPath
        self.transcriptOffset = transcriptOffset
        self.costUsd = costUsd
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.lastMessage = lastMessage
        self.templateVersion = templateVersion
        self.origin = origin
        self.parentSessionId = parentSessionId
        self.lastActivityAt = lastActivityAt?.truncatedToStorablePrecision
        self.startedAt = startedAt.truncatedToStorablePrecision
        self.endedAt = endedAt?.truncatedToStorablePrecision
        self.exitCode = exitCode
    }

    /// What the card shows when the session has no title yet.
    public var displayTitle: String {
        title ?? branch ?? String(id.prefix(8))
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case agentKind = "agent_kind"
        case taskId = "task_id"
        case workspaceId = "workspace_id"
        case worktreePath = "worktree_path"
        case branch
        case title
        case state
        case hostKind = "host_kind"
        case hostRef = "host_ref"
        case pid
        case pidStartedAt = "pid_started_at"
        case transcriptPath = "transcript_path"
        case transcriptOffset = "transcript_offset"
        case costUsd = "cost_usd"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationTokens = "cache_creation_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case lastMessage = "last_message"
        case templateVersion = "template_version"
        case origin
        case parentSessionId = "parent_session_id"
        case lastActivityAt = "last_activity_at"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case exitCode = "exit_code"
    }
}

/// One line in a session's history. Append-only: nothing here is ever updated (spec §4).
public struct SessionEvent: Codable, Identifiable, Sendable, Equatable,
                            FetchableRecord, PersistableRecord {
    public static let databaseTableName = "session_event"

    public enum Kind: String, Codable, Sendable {
        /// Came from a Claude Code hook.
        case hook
        /// The app's own doing: launched, killed, reconciled.
        case lifecycle
        case error
    }

    public var id: Int64?
    public var sessionId: String
    public var kind: Kind
    /// The hook's `hook_event_name`, or the app's own name for it.
    public var name: String
    /// JSON.
    public var payload: String?
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        sessionId: String,
        kind: Kind,
        name: String,
        payload: String? = nil,
        createdAt: Date = .storableNow
    ) {
        self.id = id
        self.sessionId = sessionId
        self.kind = kind
        self.name = name
        self.payload = payload
        self.createdAt = createdAt.truncatedToStorablePrecision
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case sessionId = "session_id"
        case kind
        case name
        case payload
        case createdAt = "created_at"
    }
}

// MARK: - Jira connection

/// A Jira account on a site.
///
/// Separate from `Board` on purpose (spec §9): several boards share one connection, so the token
/// is asked for once, and a revoked token is a problem to fix in one place rather than N.
public struct JiraConnection: Codable, Identifiable, Sendable, Equatable,
                              FetchableRecord, PersistableRecord {
    public static let databaseTableName = "jira_connection"

    public enum Status: String, Codable, Sendable {
        case ok
        case authFailed = "auth_failed"
        case unreachable
    }

    public var id: String
    /// Human name, so several connections on the same email can be told apart.
    public var label: String
    public var siteUrl: String
    public var deployment: String
    public var accountEmail: String
    /// Points at the Keychain item. Never the token itself.
    public var keychainRef: String
    public var accountId: String?
    public var displayName: String?
    public var avatarUrl: String?
    public var status: Status
    public var lastCheckedAt: Date?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        label: String,
        siteUrl: String,
        deployment: String,
        accountEmail: String,
        keychainRef: String? = nil,
        accountId: String? = nil,
        displayName: String? = nil,
        avatarUrl: String? = nil,
        status: Status = .ok,
        lastCheckedAt: Date? = nil,
        createdAt: Date = .storableNow
    ) {
        self.id = id
        self.label = label
        self.siteUrl = siteUrl
        self.deployment = deployment
        self.accountEmail = accountEmail
        self.keychainRef = keychainRef ?? id
        self.accountId = accountId
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.status = status
        self.lastCheckedAt = lastCheckedAt?.truncatedToStorablePrecision
        self.createdAt = createdAt.truncatedToStorablePrecision
    }

    /// What the connections list shows: who you are signed in as.
    public var accountDescription: String {
        displayName.map { "\($0) · \(accountEmail)" } ?? accountEmail
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case label
        case siteUrl = "site_url"
        case deployment
        case accountEmail = "account_email"
        case keychainRef = "keychain_ref"
        case accountId = "account_id"
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case status
        case lastCheckedAt = "last_checked_at"
        case createdAt = "created_at"
    }
}
