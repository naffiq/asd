import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
private func settle() async {
    try? await Task.sleep(for: .milliseconds(30))
}

@MainActor
@Suite("WorkspaceListModel")
struct WorkspaceListModelTests {

    private struct Harness {
        let database: AppDatabase
        let store: WorkspaceStore
        let settings: AppSettingsStore
        let model: WorkspaceListModel

        @MainActor
        init(_ configure: (FakeProcessRunner) async -> Void = { _ in }) async throws {
            database = try AppDatabase.inMemory()
            store = WorkspaceStore(database: database)
            settings = AppSettingsStore(database: database)

            let runner = FakeProcessRunner()
            await configure(runner)
            model = WorkspaceListModel(
                store: store,
                settings: settings,
                probe: RepositoryProbe(
                    locator: ExecutableLocator(
                        searchPaths: ["/usr/bin"],
                        probe: StubFileSystem(executables: ["/usr/bin/git"])
                    ),
                    runner: runner
                )
            )
        }
    }

    private func repository(root: String, branch: String = "main") -> (FakeProcessRunner) async -> Void {
        { runner in
            await runner.stub("git", arguments: ["rev-parse", "--show-toplevel"], output: root)
            await runner.stub("git", arguments: ["rev-parse", "--abbrev-ref", "HEAD"], output: branch)
            await runner.stub(
                "git",
                arguments: ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
                output: "origin/\(branch)"
            )
        }
    }

    // Spec §5: the resolved path must be visible and editable before anything is saved, so the
    // probe result is held for confirmation rather than written straight to the database.
    @Test("inspecting a folder proposes a workspace without saving one")
    func inspectDoesNotSave() async throws {
        let h = try await Harness(repository(root: "/dev/api"))

        await h.model.inspect(folder: "/dev/api")

        #expect(h.model.pendingFolder?.suggestedName == "api")
        #expect(try await h.store.all().isEmpty)
    }

    @Test("confirming saves the workspace with the probe's findings as defaults")
    func confirmSaves() async throws {
        let h = try await Harness(repository(root: "/dev/api", branch: "develop"))
        await h.model.inspect(folder: "/dev/api")

        let saved = await h.model.confirmPendingFolder()

        #expect(saved?.name == "api")
        #expect(saved?.repoPath == "/dev/api")
        #expect(saved?.defaultBranch == "develop")
        #expect(saved?.isGit == true)
        #expect(saved?.worktreeRoot == "/dev/.asd-worktrees/api")
        #expect(h.model.pendingFolder == nil)
    }

    @Test("a name typed by the user wins over the suggestion")
    func customNameWins() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api")

        let saved = await h.model.confirmPendingFolder(name: "  Payments API  ")

        #expect(saved?.name == "Payments API")
    }

    @Test("a blank name falls back to the suggestion instead of saving an unnamed workspace")
    func blankNameFallsBack() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api")

        let saved = await h.model.confirmPendingFolder(name: "   ")

        #expect(saved?.name == "api")
    }

    @Test("picking a subdirectory saves the repository root by default")
    func subdirectorySavesRoot() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api/packages/core")

        let saved = await h.model.confirmPendingFolder()

        #expect(saved?.repoPath == "/dev/api")
    }

    @Test("the user can insist on the subdirectory they actually picked")
    func subdirectoryCanBeKept() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api/packages/core")

        let saved = await h.model.confirmPendingFolder(useRepositoryRoot: false)

        #expect(saved?.repoPath == "/dev/api/packages/core")
    }

    // A folder of notes has nowhere to put a worktree; forcing one on would break every launch.
    @Test("a plain folder is saved as a workspace that works in place")
    func plainFolderWorksInPlace() async throws {
        let h = try await Harness { runner in
            await runner.stub("git", exitCode: 128, error: "fatal: not a git repository")
        }
        await h.model.inspect(folder: "/dev/notes")

        let saved = await h.model.confirmPendingFolder()

        #expect(saved?.isGit == false)
        #expect(saved?.useWorktree == false)
        #expect(saved?.worktreeRoot == nil)
    }

    @Test("asking for worktrees on a plain folder is refused rather than saved as a broken setup")
    func plainFolderIgnoresWorktreeRequest() async throws {
        let h = try await Harness { runner in
            await runner.stub("git", exitCode: 128, error: "fatal: not a git repository")
        }
        await h.model.inspect(folder: "/dev/notes")

        let saved = await h.model.confirmPendingFolder(useWorktree: true)

        #expect(saved?.useWorktree == false)
    }

    @Test("cancelling drops the proposal")
    func cancelDropsProposal() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api")

        h.model.cancelPendingFolder()

        #expect(h.model.pendingFolder == nil)
        #expect(await h.model.confirmPendingFolder() == nil)
    }

    // Without a global default the last rung of the working-directory chain is empty, so every
    // launch would have to ask. The first workspace fills it in.
    @Test("the first workspace becomes the global default")
    func firstWorkspaceBecomesDefault() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api")

        let saved = await h.model.confirmPendingFolder()

        #expect(h.model.defaultWorkspaceID == saved?.id)
        #expect(try await h.settings.defaultWorkspaceID() == saved?.id)
    }

    @Test("later workspaces leave the existing default alone")
    func laterWorkspacesKeepDefault() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api")
        let first = await h.model.confirmPendingFolder()

        await h.model.inspect(folder: "/dev/api")
        _ = await h.model.confirmPendingFolder(name: "second")

        #expect(h.model.defaultWorkspaceID == first?.id)
    }

    @Test("deleting the default workspace clears the default")
    func deletingDefaultClearsIt() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        await h.model.inspect(folder: "/dev/api")
        let saved = await h.model.confirmPendingFolder()!

        await h.model.delete(saved)

        #expect(h.model.defaultWorkspaceID == nil)
        #expect(try await h.settings.defaultWorkspaceID() == nil)
    }

    @Test("saved workspaces reach the list without a reload")
    func listIsObserved() async throws {
        let h = try await Harness(repository(root: "/dev/api"))
        h.model.start()
        await h.model.inspect(folder: "/dev/api")

        _ = await h.model.confirmPendingFolder()
        await settle()

        #expect(h.model.workspaces.map(\.name) == ["api"])
    }
}

@MainActor
@Suite("TaskDetailModel")
struct TaskDetailModelTests {

    private struct Harness {
        let database: AppDatabase
        let tasks: TaskStore
        let boards: BoardStore
        let workspaces: WorkspaceStore
        let settings: AppSettingsStore
        let sessions: SessionStore
        let board: Board

        @MainActor
        init() async throws {
            database = try AppDatabase.inMemory()
            tasks = TaskStore(database: database)
            boards = BoardStore(database: database)
            workspaces = WorkspaceStore(database: database)
            settings = AppSettingsStore(database: database)
            sessions = SessionStore(database: database)
            board = try await boards.create(title: "PROJ")
        }

        @MainActor
        func model(for task: TaskItem) -> TaskDetailModel {
            TaskDetailModel(
                task: task,
                tasks: tasks,
                boards: boards,
                workspaces: workspaces,
                settings: settings,
                sessions: sessions,
                resolver: WorkingDirectoryResolver(homeDirectory: "/Users/someone")
            )
        }

        @MainActor
        func newTask(title: String = "Do the thing") async throws -> TaskItem {
            try await tasks.create(title: title, status: "todo", onBoard: board.id)
        }

        /// `startedAt` is what the card orders by, so every fixture gets a distinct one.
        @MainActor
        @discardableResult
        func newSession(
            for task: TaskItem,
            state: SessionState,
            title: String,
            minutesAgo: Int
        ) async throws -> Session {
            try await sessions.create(
                Session(
                    taskId: task.id,
                    title: title,
                    state: state,
                    startedAt: Date(timeIntervalSince1970: 1_700_000_000 - Double(minutesAgo) * 60)
                )
            )
        }
    }

    @Test("loading brings in the task's boards and the available workspaces")
    func loadsContext() async throws {
        let h = try await Harness()
        try await h.workspaces.create(Workspace(name: "API", repoPath: "/dev/api"))
        let model = h.model(for: try await h.newTask())

        await model.load()

        #expect(model.boards.map(\.title) == ["PROJ"])
        #expect(model.workspaces.map(\.name) == ["API"])
    }

    @Test("edits persist")
    func editsPersist() async throws {
        let h = try await Harness()
        let model = h.model(for: try await h.newTask())
        await model.load()

        await model.setTitle("Renamed")
        await model.setDescription("A body")

        let stored = try await h.tasks.task(id: model.task.id)
        #expect(stored?.title == "Renamed")
        #expect(stored?.description == "A body")
    }

    @Test("a blank title is rejected rather than saved")
    func blankTitleRejected() async throws {
        let h = try await Harness()
        let model = h.model(for: try await h.newTask(title: "Original"))
        await model.load()

        await model.setTitle("  ")

        #expect(model.task.title == "Original")
    }

    // MARK: - Working directory preview (spec §5)

    @Test("with nothing configured the task says it needs a folder rather than guessing one")
    func noWorkspaceNeedsChoice() async throws {
        let h = try await Harness()
        let model = h.model(for: try await h.newTask())

        await model.load()

        #expect(model.workingDirectory == .needsUserChoice)
    }

    @Test("the board's default workspace is used, and named as the reason")
    func usesBoardDefault() async throws {
        let h = try await Harness()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await h.workspaces.create(workspace)
        var board = h.board
        board.defaultWorkspaceId = workspace.id
        try await h.boards.update(board)

        let model = h.model(for: try await h.newTask())
        await model.load()

        #expect(model.workingDirectory.path == "/dev/api")
        #expect(model.workingDirectory.resolution?.provenance == "default of board PROJ: workspace API")
    }

    @Test("a workspace set on the task overrides the board's default")
    func taskWorkspaceOverridesBoard() async throws {
        let h = try await Harness()
        let boardWorkspace = Workspace(name: "Board", repoPath: "/dev/board")
        let taskWorkspace = Workspace(name: "Task", repoPath: "/dev/task")
        try await h.workspaces.create(boardWorkspace)
        try await h.workspaces.create(taskWorkspace)
        var board = h.board
        board.defaultWorkspaceId = boardWorkspace.id
        try await h.boards.update(board)

        let model = h.model(for: try await h.newTask())
        await model.load()
        await model.setWorkspace(taskWorkspace.id)

        #expect(model.workingDirectory.path == "/dev/task")
        #expect(model.workingDirectory.resolution?.source == .taskWorkspace(workspaceName: "Task"))
    }

    @Test("an explicit path on the task wins over its workspace")
    func overrideWinsOverWorkspace() async throws {
        let h = try await Harness()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await h.workspaces.create(workspace)

        let model = h.model(for: try await h.newTask())
        await model.load()
        await model.setWorkspace(workspace.id)
        await model.setWorkingDirectoryOverride("/tmp/scratch")

        #expect(model.workingDirectory.path == "/tmp/scratch")
        #expect(model.workingDirectory.resolution?.source == .taskOverride)
    }

    @Test("clearing the override falls back to the next rule")
    func clearingOverrideFallsBack() async throws {
        let h = try await Harness()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await h.workspaces.create(workspace)

        let model = h.model(for: try await h.newTask())
        await model.load()
        await model.setWorkspace(workspace.id)
        await model.setWorkingDirectoryOverride("/tmp/scratch")
        await model.setWorkingDirectoryOverride("   ")

        #expect(model.workingDirectory.path == "/dev/api")
    }

    @Test("the global default is used when neither the task nor its board says anything")
    func usesGlobalDefault() async throws {
        let h = try await Harness()
        let workspace = Workspace(name: "Global", repoPath: "/dev/global")
        try await h.workspaces.create(workspace)
        try await h.settings.setDefaultWorkspaceID(workspace.id)

        let model = h.model(for: try await h.newTask())
        await model.load()

        #expect(model.workingDirectory.path == "/dev/global")
        #expect(model.workingDirectory.resolution?.source == .globalDefault(workspaceName: "Global"))
    }

    // Spec §13.13: the home directory is never chosen for the user, and choosing it deliberately
    // is called out rather than passed over.
    @Test("pointing a task at the home directory is allowed but flagged")
    func homeDirectoryIsFlagged() async throws {
        let h = try await Harness()
        let model = h.model(for: try await h.newTask())
        await model.load()

        await model.setWorkingDirectoryOverride("~")

        #expect(model.workingDirectory.path == "/Users/someone")
        #expect(model.workingDirectory.resolution?.warnings == [.isHomeDirectory])
    }

    // MARK: - The card's session list (spec §10)

    @Test("the card splits its sessions into the ones still open and the ones closed")
    func splitsActiveFromClosed() async throws {
        let h = try await Harness()
        let task = try await h.newTask()
        try await h.newSession(for: task, state: .running, title: "live", minutesAgo: 1)
        try await h.newSession(for: task, state: .ended, title: "history", minutesAgo: 2)
        let model = h.model(for: task)

        await model.load()

        #expect(await waitFor { model.activeSessions.map(\.title) == ["live"] })
        #expect(model.closedSessions.map(\.title) == ["history"])
    }

    // Spec §7: only "End Session" closes one. Everything else — a stopped agent, a crashed one,
    // one the reconciler found no process for — still has its conversation on disk, so it stays
    // with the sessions the user can act on rather than being filed away as history.
    @Test("only an ended session counts as closed; resumable and failed ones stay active")
    func onlyEndedIsClosed() async throws {
        let h = try await Harness()
        let task = try await h.newTask()
        try await h.newSession(for: task, state: .starting, title: "starting", minutesAgo: 1)
        try await h.newSession(for: task, state: .running, title: "running", minutesAgo: 2)
        try await h.newSession(for: task, state: .waitingInput, title: "waiting", minutesAgo: 3)
        try await h.newSession(for: task, state: .resumable, title: "resumable", minutesAgo: 4)
        try await h.newSession(for: task, state: .failed, title: "failed", minutesAgo: 5)
        try await h.newSession(for: task, state: .ended, title: "ended", minutesAgo: 6)
        let model = h.model(for: task)

        await model.load()

        #expect(await waitFor { model.sessions.count == 6 })
        #expect(model.activeSessions.map(\.title)
            == ["starting", "running", "waiting", "resumable", "failed"])
        #expect(model.closedSessions.map(\.title) == ["ended"])
    }

    @Test("both groups are newest first")
    func bothGroupsAreNewestFirst() async throws {
        let h = try await Harness()
        let task = try await h.newTask()
        try await h.newSession(for: task, state: .ended, title: "old closed", minutesAgo: 40)
        try await h.newSession(for: task, state: .running, title: "old live", minutesAgo: 30)
        try await h.newSession(for: task, state: .ended, title: "new closed", minutesAgo: 20)
        try await h.newSession(for: task, state: .running, title: "new live", minutesAgo: 10)
        let model = h.model(for: task)

        await model.load()

        #expect(await waitFor { model.sessions.count == 4 })
        #expect(model.activeSessions.map(\.title) == ["new live", "old live"])
        #expect(model.closedSessions.map(\.title) == ["new closed", "old closed"])
    }

    @Test("closing a session moves it across without reloading the card")
    func closingMovesTheSessionAcross() async throws {
        let h = try await Harness()
        let task = try await h.newTask()
        let session = try await h.newSession(
            for: task, state: .running, title: "live", minutesAgo: 1
        )
        let model = h.model(for: task)
        await model.load()
        #expect(await waitFor { model.activeSessions.count == 1 })

        try await h.sessions.setState(.ended, for: session.id, reason: "ended by user")

        #expect(await waitFor {
            model.activeSessions.isEmpty && model.closedSessions.map(\.title) == ["live"]
        })
    }

    @Test("another task's sessions never appear on this card")
    func otherTasksSessionsAreNotShown() async throws {
        let h = try await Harness()
        let task = try await h.newTask()
        let other = try await h.newTask(title: "Something else")
        try await h.newSession(for: task, state: .running, title: "mine", minutesAgo: 1)
        try await h.newSession(for: other, state: .ended, title: "theirs", minutesAgo: 2)
        let model = h.model(for: task)

        await model.load()

        #expect(await waitFor { model.activeSessions.map(\.title) == ["mine"] })
        #expect(model.closedSessions.isEmpty)
    }
}
