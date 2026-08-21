import ASDAgent
import ASDCore
import ASDData
import ASDHost
import Foundation

/// What launching an agent for a task would do, worked out before anything happens.
///
/// Spec §5: the resolved path is always visible, always editable, and always labelled with where
/// it came from. This is that dialog's content.
public struct LaunchPlan: Sendable, Equatable {
    /// Generated up front so it can be handed to the agent as its own session id.
    public var sessionID: String
    public var task: TaskItem?
    public var workspace: Workspace?
    public var directory: WorkingDirectoryOutcome
    /// The branch a worktree would be created on, or nil when working in place.
    public var branch: String?
    /// Where the worktree would be, which is not the same as the resolved directory.
    public var worktreePath: String?
    public var permissionMode: PermissionMode?
    /// False when the agent works directly in the folder.
    public var usesWorktree: Bool
    /// Exactly what the agent will be told about the task. Shown before launching so the user
    /// can see what goes out (spec §8) — never assembled twice.
    public var contextMarkdown: String
    /// One line the user added in the dialog. Folded into the context, and used as the opening
    /// message when the agent is told to start immediately.
    public var note: String?
    /// Whether the agent begins working the moment it launches.
    public var startsWorkingImmediately: Bool
    /// Something that will stop the launch, worked out before the user commits to it.
    public var impediment: LaunchImpediment?

    public init(
        sessionID: String,
        task: TaskItem?,
        workspace: Workspace?,
        directory: WorkingDirectoryOutcome,
        branch: String? = nil,
        worktreePath: String? = nil,
        permissionMode: PermissionMode? = nil,
        usesWorktree: Bool = false,
        contextMarkdown: String = "",
        note: String? = nil,
        startsWorkingImmediately: Bool = false,
        impediment: LaunchImpediment? = nil
    ) {
        self.sessionID = sessionID
        self.task = task
        self.workspace = workspace
        self.directory = directory
        self.branch = branch
        self.worktreePath = worktreePath
        self.permissionMode = permissionMode
        self.usesWorktree = usesWorktree
        self.contextMarkdown = contextMarkdown
        self.note = note
        self.startsWorkingImmediately = startsWorkingImmediately
        self.impediment = impediment
    }

    /// Whether the plan can be carried out.
    public var isReady: Bool { directory.resolution != nil && impediment == nil }

    /// The directory the agent will actually start in — the worktree when there is one.
    public var effectiveDirectory: String? {
        worktreePath ?? directory.path
    }

    /// The first message, when the agent is told to start working. The user's own line wins:
    /// "focus on the parser first" is a better instruction than anything generic.
    public var openingMessage: String? {
        guard startsWorkingImmediately else { return nil }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? PromptBuilder.defaultOpeningInstruction : trimmed
    }
}

/// Something known in advance that would make the launch fail.
///
/// Worked out while planning rather than discovered inside git, so the dialog can say what is
/// wrong and offer the way round it instead of failing with a message about object names.
public enum LaunchImpediment: Sendable, Equatable {
    case repositoryHasNoCommits(path: String)

    public var explanation: String {
        switch self {
        case .repositoryHasNoCommits(let path):
            "\(path) has no commits yet, so there is nothing for a worktree to branch from."
        }
    }

    /// What the user can do about it, in the dialog.
    public var remedy: String {
        switch self {
        case .repositoryHasNoCommits:
            "Make a first commit, or let the agent work directly in the repository."
        }
    }
}

public enum LaunchError: Error, Equatable, LocalizedError {
    /// Spec §13.13: no folder was resolved, and one is never invented.
    case needsDirectory
    case agentUnavailable(String)
    case hostUnavailable(String)
    case blocked(LaunchImpediment)
    /// The agent has no record of this conversation, so resuming would open a terminal that
    /// closes again immediately.
    case conversationNotFound(sessionID: String)

    /// Shown to the user, so it has to read as a sentence rather than as a case name.
    public var errorDescription: String? {
        switch self {
        case .needsDirectory:
            "No folder is set for this task yet."
        case .agentUnavailable(let detail), .hostUnavailable(let detail):
            detail
        case .blocked(let impediment):
            "\(impediment.explanation) \(impediment.remedy)"
        case .conversationNotFound:
            "The agent has no record of this conversation, so it cannot be resumed. "
                + "This happens when a session ended before the agent saved anything. "
                + "Run a new agent on this task instead."
        }
    }
}

/// Turns "run an agent on this task" into a live session.
///
/// The order matters and is the spec's (§5): resolve the directory, prepare the worktree, record
/// the session, then spawn. The record exists before the process does, so a spawn that fails
/// still leaves something to look at.
@MainActor
public final class SessionLauncher {
    private let sessions: SessionStore
    private let boards: BoardStore
    private let tasks: TaskStore
    private let workspaces: WorkspaceStore
    private let settings: AppSettingsStore
    private let host: any SessionHost
    private let adapter: any AgentAdapter
    private let worktrees: WorktreeManager
    private let resolver: WorkingDirectoryResolver
    private let fileWriter: any FileSystemWriting
    private let contextDirectory: String

    public init(
        sessions: SessionStore,
        boards: BoardStore,
        tasks: TaskStore,
        workspaces: WorkspaceStore,
        settings: AppSettingsStore,
        host: any SessionHost,
        adapter: any AgentAdapter,
        worktrees: WorktreeManager = WorktreeManager(),
        resolver: WorkingDirectoryResolver = WorkingDirectoryResolver(),
        fileWriter: any FileSystemWriting = SystemFileSystem(),
        contextDirectory: String = SessionLauncher.defaultContextDirectory()
    ) {
        self.sessions = sessions
        self.boards = boards
        self.tasks = tasks
        self.workspaces = workspaces
        self.settings = settings
        self.host = host
        self.adapter = adapter
        self.worktrees = worktrees
        self.resolver = resolver
        self.fileWriter = fileWriter
        self.contextDirectory = contextDirectory
    }

    /// Context files live beside the database rather than in the system temp directory: they are
    /// what the agent was actually told, and are worth being able to look at afterwards.
    public static func defaultContextDirectory() -> String {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first
        return support?.appendingPathComponent("ASD/contexts").path
            ?? NSTemporaryDirectory() + "asd-contexts"
    }

    // MARK: - Planning

    /// Works out where an agent for this task would open, and what would be created.
    public func plan(
        for task: TaskItem,
        userChoice: String? = nil,
        note: String? = nil,
        startsWorkingImmediately: Bool? = nil,
        /// Overrides the workspace's setting, so the dialog can offer "work in place" as the way
        /// past an impediment.
        useWorktree: Bool? = nil
    ) async throws -> LaunchPlan {
        let board = try await tasks.boards(forTask: task.id).first
        let taskWorkspace = try await workspaces.reference(id: task.workspaceId)
        let boardWorkspace = try await workspaces.reference(id: board?.defaultWorkspaceId)
        let globalWorkspace = try await workspaces.reference(id: settings.defaultWorkspaceID())

        let outcome = resolver.resolve(
            WorkingDirectoryInputs(
                userChoice: userChoice,
                taskWorkingDirectoryOverride: task.workingDirOverride,
                taskWorkspace: taskWorkspace,
                boardDefaultWorkspace: boardWorkspace,
                boardTitle: board?.title,
                globalDefaultWorkspace: globalWorkspace,
                existingSessionPaths: try await sessions.worktreePaths(forTask: task.id)
            )
        )

        let sessionID = UUID().uuidString
        // Which workspace record the resolved path belongs to, if any: a one-off path typed into
        // the dialog belongs to none, and then there is no worktree configuration to apply.
        let workspace = try await workspaceOwning(path: outcome.path, task: task, board: board)

        // `??` takes an autoclosure, which cannot await; the fallback is read explicitly.
        let startsImmediately: Bool
        if let startsWorkingImmediately {
            startsImmediately = startsWorkingImmediately
        } else {
            startsImmediately = try await settings.startsWorkingImmediately()
        }

        guard let path = outcome.path else {
            return LaunchPlan(
                sessionID: sessionID,
                task: task,
                workspace: workspace,
                directory: outcome,
                contextMarkdown: PromptBuilder.build(
                    Self.promptContext(task: task, workspace: workspace, note: note)
                ),
                note: note,
                startsWorkingImmediately: startsImmediately
            )
        }

        let usesWorktree = (workspace?.isGit ?? false)
            && (useWorktree ?? workspace?.useWorktree ?? false)
        let request = worktreeRequest(
            sessionID: sessionID,
            task: task,
            workspace: workspace,
            path: path
        )

        return LaunchPlan(
            sessionID: sessionID,
            task: task,
            workspace: workspace,
            directory: outcome,
            branch: usesWorktree ? WorktreeManager.branchName(for: request) : nil,
            worktreePath: usesWorktree ? WorktreeManager.worktreePath(for: request) : nil,
            permissionMode: PermissionMode(stored: workspace?.permissionMode),
            usesWorktree: usesWorktree,
            contextMarkdown: PromptBuilder.build(
                Self.promptContext(
                    task: task,
                    workspace: workspace,
                    branch: usesWorktree ? WorktreeManager.branchName(for: request) : nil,
                    workingDirectory: usesWorktree
                        ? WorktreeManager.worktreePath(for: request)
                        : path,
                    note: note
                )
            ),
            note: note,
            startsWorkingImmediately: startsImmediately,
            impediment: usesWorktree
                ? try await impediment(forRepository: workspace?.repoPath ?? path)
                : nil
        )
    }

    /// Checks the things that would make `git worktree add` fail, before the user commits to a
    /// launch that cannot work.
    private func impediment(forRepository repository: String) async throws -> LaunchImpediment? {
        let hasCommits = (try? await worktrees.hasCommits(inRepository: repository)) ?? true
        return hasCommits ? nil : .repositoryHasNoCommits(path: repository)
    }

    /// What the agent is told about the task (spec §8).
    static func promptContext(
        task: TaskItem,
        workspace: Workspace?,
        branch: String? = nil,
        workingDirectory: String? = nil,
        note: String? = nil
    ) -> PromptContext {
        PromptContext(
            taskKey: task.externalKey,
            title: task.title,
            description: task.description,
            branch: branch,
            repositoryName: workspace?.name,
            workingDirectory: workingDirectory,
            externalURL: task.externalUrl,
            note: note
        )
    }

    // MARK: - Launching

    /// Carries out a plan. Throws before creating anything if the plan is not ready.
    @discardableResult
    public func launch(_ plan: LaunchPlan) async throws -> Session {
        guard let directory = plan.directory.path else { throw LaunchError.needsDirectory }
        if let impediment = plan.impediment { throw LaunchError.blocked(impediment) }
        guard await adapter.isAvailable() else {
            throw LaunchError.agentUnavailable("The agent's binary was not found.")
        }
        guard await host.isAvailable() else {
            throw LaunchError.hostUnavailable("tmux is not installed.")
        }

        let worktree = try await worktrees.prepare(
            worktreeRequest(
                sessionID: plan.sessionID,
                task: plan.task,
                workspace: plan.workspace,
                path: directory,
                useWorktree: plan.usesWorktree
            )
        )

        // The record goes in before the process starts, so a spawn that fails still leaves
        // something the user can see and retry from, rather than nothing at all.
        var session = Session(
            id: plan.sessionID,
            agentKind: adapter.kind,
            taskId: plan.task?.id,
            workspaceId: plan.workspace?.id,
            worktreePath: worktree.path,
            branch: worktree.branch,
            state: .starting,
            templateVersion: PromptBuilder.version,
            origin: .tracker
        )
        try await sessions.create(session)

        do {
            // Written before the agent starts, because the agent reads it as it launches. A
            // failure here is not fatal: an agent with no context is worse than one with it, but
            // still better than no session at all.
            let contextPath = writeContextFile(plan)

            let command = try await adapter.launchCommand(
                AgentLaunchRequest(
                    sessionID: plan.sessionID,
                    taskID: plan.task?.id,
                    workingDirectory: worktree.path,
                    contextFilePath: contextPath,
                    permissionMode: plan.permissionMode,
                    allowedTools: Self.allowedTools(plan.workspace),
                    initialPrompt: plan.openingMessage
                )
            )

            let reference = TmuxSessionHost.sessionName(
                taskKey: plan.task?.externalKey ?? plan.task?.title,
                suffix: WorktreeManager.shortID(plan.sessionID)
            )
            let hostSession = try await host.spawn(
                SpawnRequest(
                    reference: reference,
                    command: command.argv,
                    workingDirectory: worktree.path,
                    environment: command.environment
                )
            )

            try await sessions.attachHost(
                sessionID: session.id,
                hostKind: host.kind,
                hostRef: hostSession.reference,
                pid: hostSession.processID.map(Int.init),
                pidStartedAt: hostSession.createdAt
            )

            // The host confirming the session exists is not the same as the agent being ready —
            // that arrives with the SessionStart hook in M3. It is still evidence from the host
            // rather than from the screen, which is what invariant §2.2 forbids.
            try await sessions.setState(.running, for: session.id, reason: "spawned")

            session = try await sessions.session(id: session.id) ?? session
            return session
        } catch {
            try await sessions.setState(
                .failed,
                for: session.id,
                reason: "spawn failed",
                payload: String(describing: error)
            )
            throw error
        }
    }

    // MARK: - Resuming

    /// Brings a session back. Spec §7: the process is gone, the conversation is not.
    @discardableResult
    public func resume(_ session: Session) async throws -> Session {
        guard let directory = session.worktreePath else { throw LaunchError.needsDirectory }

        // Checked before spawning: `claude --resume` with an id it does not know exits at once,
        // which shows up as a terminal that opens and vanishes with nothing said.
        guard await adapter.hasStoredConversation(
            sessionID: session.id,
            workingDirectory: directory
        ) else {
            try? await sessions.setState(
                .failed,
                for: session.id,
                reason: "the agent has no record of this conversation"
            )
            throw LaunchError.conversationNotFound(sessionID: session.id)
        }

        let workspace = try await workspaces.workspace(id: session.workspaceId ?? "")
        let command = try await adapter.resumeCommand(
            AgentResumeRequest(
                sessionID: session.id,
                taskID: session.taskId,
                workingDirectory: directory,
                permissionMode: PermissionMode(stored: workspace?.permissionMode)
            )
        )

        // A new host session for the same app session: the tmux session it used is long gone.
        let reference = TmuxSessionHost.sessionName(
            taskKey: session.branch ?? session.title,
            suffix: WorktreeManager.shortID(session.id)
        )

        do {
            let hostSession = try await host.spawn(
                SpawnRequest(
                    reference: reference,
                    command: command.argv,
                    workingDirectory: directory,
                    environment: command.environment
                )
            )
            try await sessions.attachHost(
                sessionID: session.id,
                hostKind: host.kind,
                hostRef: hostSession.reference,
                pid: hostSession.processID.map(Int.init),
                pidStartedAt: hostSession.createdAt
            )
            try await sessions.setState(.running, for: session.id, reason: "resumed")
        } catch {
            try await sessions.setState(
                .failed,
                for: session.id,
                reason: "resume failed",
                payload: String(describing: error)
            )
            throw error
        }

        return try await sessions.session(id: session.id) ?? session
    }

    // MARK: - Attaching

    /// What a terminal view should run to show this session.
    public func attachCommand(for session: Session) -> ProcessInvocation? {
        guard let reference = session.hostRef else { return nil }
        return host.attachCommand(reference: reference)
    }

    // MARK: - Internals

    /// Returns the path the context was written to, or nil if it could not be written.
    private func writeContextFile(_ plan: LaunchPlan) -> String? {
        guard !plan.contextMarkdown.isEmpty else { return nil }
        let path = "\(contextDirectory)/\(plan.sessionID).md"
        do {
            try fileWriter.write(Data(plan.contextMarkdown.utf8), toPath: path)
            return path
        } catch {
            return nil
        }
    }

    private func worktreeRequest(
        sessionID: String,
        task: TaskItem?,
        workspace: Workspace?,
        path: String,
        useWorktree: Bool? = nil
    ) -> WorktreeRequest {
        WorktreeRequest(
            repositoryPath: workspace?.repoPath ?? path,
            isGitRepository: workspace?.isGit ?? false,
            useWorktree: useWorktree ?? workspace?.useWorktree ?? false,
            worktreeRoot: workspace?.worktreeRoot,
            branchTemplate: workspace?.branchTemplate,
            taskKey: task?.externalKey ?? task?.title,
            sessionID: sessionID,
            defaultBranch: workspace?.defaultBranch ?? "main",
            setupCommand: workspace?.setupCommand
        )
    }

    /// The workspace whose repository is the resolved path, if any.
    ///
    /// A path typed into the launch dialog belongs to no workspace, and then there is nothing to
    /// apply — no branch template, no setup command, no worktree.
    private func workspaceOwning(
        path: String?,
        task: TaskItem,
        board: Board?
    ) async throws -> Workspace? {
        guard let path else { return nil }

        for id in [task.workspaceId, board?.defaultWorkspaceId, try await settings.defaultWorkspaceID()] {
            guard let id, let workspace = try await workspaces.workspace(id: id) else { continue }
            if workspace.repoPath == path { return workspace }
        }
        return nil
    }

    private static func allowedTools(_ workspace: Workspace?) -> [String] {
        guard let raw = workspace?.allowedTools, !raw.isEmpty else { return [] }
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
