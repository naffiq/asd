import ASDAgent
import ASDCore
import ASDData
import ASDHost
import Foundation
import Observation

/// One task's detail view, including where an agent for it would open.
///
/// The working-directory preview is the point: spec §5 insists the resolved path is visible with
/// its provenance long before anything is launched, so the user never has to guess.
@Observable
@MainActor
public final class TaskDetailModel {
    public private(set) var task: TaskItem
    public private(set) var boards: [Board] = []
    public private(set) var workspaces: [Workspace] = []
    public private(set) var workingDirectory: WorkingDirectoryOutcome = .needsUserChoice
    /// This task's sessions, newest first.
    public private(set) var sessions: [Session] = []
    /// The plan awaiting confirmation in the launch dialog, if one is open.
    public private(set) var pendingLaunch: LaunchPlan?
    public private(set) var isLaunching = false
    public private(set) var lastError: String?

    private let tasksStore: TaskStore
    private let boardsStore: BoardStore
    private let workspacesStore: WorkspaceStore
    private let settings: AppSettingsStore
    private let sessionsStore: SessionStore
    private let launcher: SessionLauncher?
    /// Optional so the model can be built without one in tests, exactly like `launcher`.
    private let terminator: SessionTerminator?
    private let resolver: WorkingDirectoryResolver
    private nonisolated let sessionObservation = ObservationHandle()

    public init(
        task: TaskItem,
        tasks: TaskStore,
        boards: BoardStore,
        workspaces: WorkspaceStore,
        settings: AppSettingsStore,
        sessions: SessionStore,
        launcher: SessionLauncher? = nil,
        terminator: SessionTerminator? = nil,
        resolver: WorkingDirectoryResolver = WorkingDirectoryResolver()
    ) {
        self.task = task
        self.tasksStore = tasks
        self.boardsStore = boards
        self.workspacesStore = workspaces
        self.settings = settings
        self.sessionsStore = sessions
        self.launcher = launcher
        self.terminator = terminator
        self.resolver = resolver
    }

    deinit {
        sessionObservation.cancel()
    }

    public func load() async {
        await perform {
            task = try await tasksStore.task(id: task.id) ?? task
            boards = try await tasksStore.boards(forTask: task.id)
            workspaces = try await workspacesStore.all()
        }
        startObservingSessions()
        await refreshWorkingDirectory()
    }

    private func startObservingSessions() {
        sessionObservation.start { [sessionsStore, task] in
            Task {
                do {
                    for try await sessions in sessionsStore.observeSessions(forTask: task.id) {
                        self.sessions = sessions
                        // A new session changes the "already running elsewhere" warning.
                        await self.refreshWorkingDirectory()
                    }
                } catch {
                    self.lastError = Self.message(for: error)
                }
            }
        }
    }

    public func stop() {
        sessionObservation.cancel()
    }

    // MARK: - Running an agent

    public var canRunAgent: Bool { launcher != nil }

    /// Works out what launching would do, for the confirmation dialog. Creates nothing.
    ///
    /// Re-run whenever the user changes anything in the dialog, so the context preview always
    /// shows what would actually go out (spec §8).
    public func prepareLaunch(
        userChoice: String? = nil,
        note: String? = nil,
        startsWorkingImmediately: Bool? = nil,
        useWorktree: Bool? = nil
    ) async {
        guard let launcher else { return }
        await perform {
            pendingLaunch = try await launcher.plan(
                for: task,
                userChoice: userChoice ?? pendingLaunch?.directory.path,
                note: note ?? pendingLaunch?.note,
                startsWorkingImmediately: startsWorkingImmediately
                    ?? pendingLaunch?.startsWorkingImmediately,
                useWorktree: useWorktree ?? pendingLaunch.map { $0.usesWorktree ? nil : false } ?? nil
            )
        }
    }

    /// Remembers the choice for next time, as the dialog promises.
    public func rememberStartPreference(_ value: Bool) async {
        await perform { try await settings.setStartsWorkingImmediately(value) }
    }

    public func cancelLaunch() {
        pendingLaunch = nil
    }

    /// Carries out the pending plan. Returns the session so the caller can open a terminal on it.
    @discardableResult
    public func confirmLaunch() async -> Session? {
        guard let launcher, let plan = pendingLaunch, plan.isReady else { return nil }
        isLaunching = true
        defer { isLaunching = false }

        var launched: Session?
        await perform { launched = try await launcher.launch(plan) }
        if launched != nil { pendingLaunch = nil }
        return launched
    }

    @discardableResult
    public func resume(_ session: Session) async -> Session? {
        guard let launcher else { return nil }
        var resumed: Session?
        await perform { resumed = try await launcher.resume(session) }
        return resumed
    }

    public func attachCommand(for session: Session) -> ProcessInvocation? {
        launcher?.attachCommand(for: session)
    }

    /// Stops the agent and leaves the session resumable.
    ///
    /// Not "end": spec §7 and the app's own vocabulary keep these apart, because a button that
    /// reads as final is a button nobody presses. The conversation stays on disk and `Resume`
    /// picks it straight back up.
    public func stopAgent(_ session: Session) async {
        guard let terminator else { return }
        _ = await terminator.stop(session)
    }

    /// Whether stopping is offered at all. False in a model built without a terminator, so the
    /// control is absent rather than present and inert.
    public var canStopAgent: Bool { terminator != nil }

    // MARK: - The session list (spec §10)

    /// Sessions that are still open — running, waiting for the user, or resumable.
    ///
    /// Spec §7: a session that lost its process is `resumable`, not closed; its conversation is
    /// still on disk and `Resume` still works. Filing those away with the history would say the
    /// opposite, which is exactly the misreading that makes people avoid "Stop".
    public var activeSessions: [Session] {
        sessions.filter { !$0.state.isFinished }
    }

    /// Sessions closed deliberately with "End Session". History: nothing here can be resumed.
    public var closedSessions: [Session] {
        sessions.filter(\.state.isFinished)
    }

    public var isEditable: Bool { !task.isReadOnly }

    // MARK: - Editing

    public func setTitle(_ title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEditable, !trimmed.isEmpty, trimmed != task.title else { return }
        var updated = task
        updated.title = trimmed
        await save(updated)
    }

    public func setDescription(_ description: String) async {
        guard isEditable else { return }
        var updated = task
        updated.description = description.isEmpty ? nil : description
        guard updated != task else { return }
        await save(updated)
    }

    public func setWorkspace(_ workspaceID: String?) async {
        guard isEditable else { return }
        var updated = task
        updated.workspaceId = workspaceID
        await save(updated)
        await refreshWorkingDirectory()
    }

    /// An arbitrary path on the task, overriding its workspace.
    public func setWorkingDirectoryOverride(_ path: String?) async {
        guard isEditable else { return }
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = task
        updated.workingDirOverride = (trimmed?.isEmpty ?? true) ? nil : trimmed
        await save(updated)
        await refreshWorkingDirectory()
    }

    // MARK: - Working directory

    /// Walks the chain in spec §5 for this task, on the first board it belongs to.
    public func refreshWorkingDirectory() async {
        await perform {
            let board = boards.first
            let inputs = WorkingDirectoryInputs(
                taskWorkingDirectoryOverride: task.workingDirOverride,
                taskWorkspace: try await workspacesStore.reference(id: task.workspaceId),
                boardDefaultWorkspace: try await workspacesStore.reference(
                    id: board?.defaultWorkspaceId
                ),
                boardTitle: board?.title,
                globalDefaultWorkspace: try await workspacesStore.reference(
                    id: settings.defaultWorkspaceID()
                ),
                existingSessionPaths: sessions.compactMap(\.worktreePath)
            )
            workingDirectory = resolver.resolve(inputs)
        }
    }

    // MARK: - Internals

    private func save(_ updated: TaskItem) async {
        await perform {
            try await tasksStore.update(updated)
            task = updated
        }
    }

    private func perform(_ work: @MainActor () async throws -> Void) async {
        do {
            try await work()
            lastError = nil
        } catch {
            lastError = Self.message(for: error)
        }
    }

    /// A message worth showing. `String(describing:)` on an error prints its case name, which
    /// tells the user nothing.
    static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
