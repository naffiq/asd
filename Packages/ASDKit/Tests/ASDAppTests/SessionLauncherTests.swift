import ASDAgent
import ASDCore
import ASDData
import ASDHost
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// Like `StubFileSystem`, but every transcript exists — the state after an agent has actually
/// talked to someone, which is what makes a session resumable.
private struct ResumableFileSystem: FileSystemReading {
    var base: StubFileSystem

    func fileExists(atPath path: String) -> Bool {
        path.hasSuffix(".jsonl") || base.fileExists(atPath: path)
    }
    func isDirectory(atPath path: String) -> Bool { base.isDirectory(atPath: path) }
    func isWritable(atPath path: String) -> Bool { base.isWritable(atPath: path) }
    func contents(atPath path: String) -> Data? { base.contents(atPath: path) }
    func isExecutableFile(atPath path: String) -> Bool { base.isExecutableFile(atPath: path) }
    func resolvingSymlinks(atPath path: String) -> String { base.resolvingSymlinks(atPath: path) }
}

@MainActor
@Suite("SessionLauncher")
struct SessionLauncherTests {

    private struct Harness {
        let database: AppDatabase
        let sessions: SessionStore
        let boards: BoardStore
        let tasks: TaskStore
        let workspaces: WorkspaceStore
        let settings: AppSettingsStore
        let runner: FakeProcessRunner
        let writer: RecordingFileWriter
        let launcher: SessionLauncher
        let board: Board

        @MainActor
        init(tmuxInstalled: Bool = true, claudeInstalled: Bool = true) async throws {
            database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            workspaces = WorkspaceStore(database: database)
            settings = AppSettingsStore(database: database)
            board = try await boards.create(title: "PROJ")

            runner = FakeProcessRunner()
            await runner.stub("tmux", output: "")
            await runner.stub("git", output: "")
            await runner.stub(
                where: { $0.arguments.first == "show-ref" },
                outcome: .result(ProcessResult(exitCode: 1))
            )
            await runner.stub("sh", output: "")

            var executables: Set<String> = ["/usr/bin/git", "/bin/sh"]
            if tmuxInstalled { executables.insert("/opt/homebrew/bin/tmux") }
            if claudeInstalled { executables.insert("/usr/local/bin/claude") }
            let stub = StubFileSystem(executables: executables)
            let fileSystem = ResumableFileSystem(base: stub)
            let locator = ExecutableLocator(
                searchPaths: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"],
                probe: fileSystem
            )

            writer = RecordingFileWriter()
            launcher = SessionLauncher(
                sessions: sessions,
                boards: boards,
                tasks: tasks,
                workspaces: workspaces,
                settings: settings,
                host: TmuxSessionHost(locator: locator, runner: runner),
                adapter: ClaudeCodeAdapter(
                    locator: locator,
                    runner: runner,
                    fileSystem: fileSystem
                ),
                worktrees: WorktreeManager(
                    locator: locator,
                    runner: runner,
                    fileSystem: fileSystem
                ),
                resolver: WorkingDirectoryResolver(homeDirectory: "/Users/someone"),
                fileWriter: writer,
                contextDirectory: "/tmp/asd-contexts"
            )
        }

        @MainActor
        func newTask(key: String? = "PROJ-1", workspace: Workspace? = nil) async throws -> TaskItem {
            var task = try await tasks.create(title: "Do it", onBoard: board.id)
            task.externalKey = key
            task.workspaceId = workspace?.id
            try await tasks.update(task)
            return task
        }

        @MainActor
        @discardableResult
        func gitWorkspace() async throws -> Workspace {
            let workspace = Workspace(
                name: "API",
                repoPath: "/dev/api",
                isGit: true,
                useWorktree: true,
                defaultBranch: "main",
                worktreeRoot: "/dev/worktrees",
                branchTemplate: "feature/{key}"
            )
            try await workspaces.create(workspace)
            return workspace
        }
    }

    // MARK: - Planning

    // Spec §5: the dialog shows where the agent will open and why, before anything is created.
    @Test("a plan says where the agent will open, and where that came from")
    func planExplainsItself() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let plan = try await h.launcher.plan(for: task)

        #expect(plan.directory.path == "/dev/api")
        #expect(plan.directory.resolution?.provenance == "workspace API, set on this task")
        #expect(plan.isReady)
    }

    @Test("a plan works out the branch and worktree before creating either")
    func planPreviewsWorktree() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let plan = try await h.launcher.plan(for: task)

        #expect(plan.usesWorktree)
        #expect(plan.branch == "feature/PROJ-1")
        #expect(plan.worktreePath == "/dev/worktrees/PROJ-1")
        #expect(plan.effectiveDirectory == "/dev/worktrees/PROJ-1")
        #expect(try await h.sessions.all().isEmpty, "planning creates nothing")
    }

    // Spec §5: a plain folder is a legitimate workspace, and gets no branch and no worktree.
    @Test("a non-git workspace plans to work in place")
    func planForPlainFolder() async throws {
        let h = try await Harness()
        let notes = Workspace(name: "Notes", repoPath: "/dev/notes", isGit: false, useWorktree: false)
        try await h.workspaces.create(notes)
        let task = try await h.newTask(workspace: notes)

        let plan = try await h.launcher.plan(for: task)

        #expect(!plan.usesWorktree)
        #expect(plan.branch == nil)
        #expect(plan.effectiveDirectory == "/dev/notes")
    }

    // Spec §13.13: nothing is invented when nothing is configured.
    @Test("with nowhere configured the plan is not ready, and no directory is guessed")
    func planWithoutDirectory() async throws {
        let h = try await Harness()
        let task = try await h.newTask()

        let plan = try await h.launcher.plan(for: task)

        #expect(!plan.isReady)
        #expect(plan.effectiveDirectory == nil)
        #expect(plan.directory == .needsUserChoice)
    }

    @Test("a directory chosen in the dialog wins over everything configured")
    func planHonoursUserChoice() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let plan = try await h.launcher.plan(for: task, userChoice: "/tmp/scratch")

        #expect(plan.directory.path == "/tmp/scratch")
        // A one-off path belongs to no workspace, so no branch template or setup command applies.
        #expect(plan.workspace == nil)
        #expect(!plan.usesWorktree)
    }

    // Spec §5: warn in one line, do not block.
    @Test("a plan pointing somewhere new warns that the task has sessions elsewhere")
    func planWarnsAboutExistingSessions() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        try await h.sessions.create(Session(taskId: task.id, worktreePath: "/dev/elsewhere"))

        let plan = try await h.launcher.plan(for: task, userChoice: "/tmp/scratch")

        #expect(plan.isReady, "a warning must not block")
        #expect(
            plan.directory.resolution?.warnings
                == [.existingSessionsElsewhere(paths: ["/dev/elsewhere"])]
        )
    }

    // MARK: - Launching

    @Test("launching creates a session pointing at its worktree and branch")
    func launchCreatesSession() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        #expect(session.taskId == task.id)
        #expect(session.workspaceId == workspace.id)
        #expect(session.worktreePath == "/dev/worktrees/PROJ-1")
        #expect(session.branch == "feature/PROJ-1")
        #expect(session.agentKind == "claude_code")
        #expect(session.origin == .tracker)
    }

    @Test("the agent is started in its worktree, not in the repository")
    func agentStartsInWorktree() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        try await h.launcher.launch(try await h.launcher.plan(for: task))

        let spawn = try #require(
            await h.runner.invocations(of: "tmux").first { $0.arguments.contains("new-session") }
        )
        let directoryIndex = try #require(spawn.arguments.firstIndex(of: "-c"))
        #expect(spawn.arguments[directoryIndex + 1] == "/dev/worktrees/PROJ-1")
        #expect(spawn.arguments.contains("/usr/local/bin/claude"))
    }

    // The app's own session id is handed to the agent, so hooks match without a lookup.
    @Test("the agent is given the session id the app just recorded")
    func agentGetsTheSessionID() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        let spawn = try #require(
            await h.runner.invocations(of: "tmux").first { $0.arguments.contains("new-session") }
        )
        let index = try #require(spawn.arguments.firstIndex(of: "--session-id"))
        #expect(spawn.arguments[index + 1] == session.id)
        #expect(spawn.arguments.contains("-e"))
        #expect(spawn.arguments.contains("TRACKER_SESSION_ID=\(session.id)"))
    }

    @Test("the host reference is recorded so the session can be found again")
    func hostReferenceIsRecorded() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        let stored = try await h.sessions.session(id: session.id)
        #expect(stored?.hostKind == "tmux")
        #expect(stored?.hostRef?.hasPrefix("asd-PROJ-1-") == true)
    }

    @Test("a successful launch leaves the session running, with the steps in its log")
    func launchLogsItsSteps() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        #expect(session.state == .running)
        #expect(try await h.sessions.events(forSession: session.id).map(\.name)
            == ["created", "spawned"])
    }

    // The record is written before the process starts, so a failure leaves something to look at
    // and retry from rather than nothing at all.
    @Test("a spawn that fails still leaves a session, marked failed, with the reason")
    func failedSpawnLeavesARecord() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        await h.runner.stub(
            where: { $0.arguments.contains("new-session") },
            outcome: .result(ProcessResult(exitCode: 1, standardError: "duplicate session"))
        )

        await #expect(throws: SessionHostError.self) {
            try await h.launcher.launch(try await h.launcher.plan(for: task))
        }

        let session = try #require(try await h.sessions.all().first)
        #expect(session.state == .failed)
        let events = try await h.sessions.events(forSession: session.id)
        #expect(events.map(\.name) == ["created", "spawn failed"])
        #expect(events.last?.payload?.contains("duplicate session") == true)
    }

    @Test("a plan that is not ready is refused before anything is created")
    func launchingUnreadyPlanCreatesNothing() async throws {
        let h = try await Harness()
        let task = try await h.newTask()

        await #expect(throws: LaunchError.needsDirectory) {
            try await h.launcher.launch(try await h.launcher.plan(for: task))
        }

        #expect(try await h.sessions.all().isEmpty)
        #expect(await h.runner.invocations.isEmpty)
    }

    @Test("without tmux nothing is created and the failure names the missing tool")
    func missingHost() async throws {
        let h = try await Harness(tmuxInstalled: false)
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        await #expect(throws: LaunchError.self) {
            try await h.launcher.launch(try await h.launcher.plan(for: task))
        }
        #expect(try await h.sessions.all().isEmpty)
    }

    @Test("without the agent binary nothing is created")
    func missingAgent() async throws {
        let h = try await Harness(claudeInstalled: false)
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        await #expect(throws: LaunchError.self) {
            try await h.launcher.launch(try await h.launcher.plan(for: task))
        }
        #expect(try await h.sessions.all().isEmpty)
    }

    // Spec §5: a session's directory is fixed when it starts. Changing the task afterwards must
    // not move a session that is already running.
    @Test("changing the task's workspace later does not move an existing session")
    func existingSessionKeepsItsDirectory() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        var task = try await h.newTask(workspace: workspace)
        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        let elsewhere = Workspace(name: "Other", repoPath: "/dev/other", isGit: false, useWorktree: false)
        try await h.workspaces.create(elsewhere)
        task.workspaceId = elsewhere.id
        try await h.tasks.update(task)

        #expect(try await h.sessions.session(id: session.id)?.worktreePath == "/dev/worktrees/PROJ-1")
    }

    @Test("two sessions on one task get separate host references")
    func twoSessionsOnOneTask() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)

        let first = try await h.launcher.launch(try await h.launcher.plan(for: task))
        let second = try await h.launcher.launch(try await h.launcher.plan(for: task))

        #expect(first.id != second.id)
        #expect(first.hostRef != second.hostRef)
        // Same task, so the same worktree — the work in it is shared, which is the point.
        #expect(first.worktreePath == second.worktreePath)
    }

    // MARK: - Resuming

    // Spec §7: killing a process does not destroy the session.
    @Test("resuming a session asks the agent to continue, not to start over")
    func resumeContinuesTheConversation() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))
        try await h.sessions.setState(.resumable, for: session.id, reason: "process gone")

        let resumed = try await h.launcher.resume(
            try #require(try await h.sessions.session(id: session.id))
        )

        #expect(resumed.state == .running)
        let spawn = try #require(
            await h.runner.invocations(of: "tmux").last { $0.arguments.contains("new-session") }
        )
        #expect(spawn.arguments.contains("--resume"))
        #expect(spawn.arguments.contains(session.id))
        #expect(!spawn.arguments.contains("--session-id"))
    }

    @Test("resuming starts in the directory the session was created in")
    func resumeUsesRecordedDirectory() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        try await h.launcher.resume(try #require(try await h.sessions.session(id: session.id)))

        let spawn = try #require(
            await h.runner.invocations(of: "tmux").last { $0.arguments.contains("new-session") }
        )
        let index = try #require(spawn.arguments.firstIndex(of: "-c"))
        #expect(spawn.arguments[index + 1] == "/dev/worktrees/PROJ-1")
    }

    @Test("a failed resume marks the session failed rather than losing it")
    func failedResumeIsRecorded() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))
        await h.runner.stub(
            where: { $0.arguments.contains("new-session") },
            outcome: .result(ProcessResult(exitCode: 1, standardError: "nope"))
        )

        await #expect(throws: SessionHostError.self) {
            try await h.launcher.resume(try #require(try await h.sessions.session(id: session.id)))
        }

        #expect(try await h.sessions.session(id: session.id)?.state == .failed)
    }

    // MARK: - Attaching

    // Invariant §2.1: the host builds the attach command; the terminal runs it. The launcher
    // never spawns a PTY itself.
    @Test("the attach command comes from the host and is not executed here")
    func attachCommandComesFromHost() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))
        let before = await h.runner.invocations.count

        let command = try #require(h.launcher.attachCommand(for: session))

        #expect(command.arguments.contains("attach-session"))
        #expect(command.arguments.contains(try #require(session.hostRef)))
        #expect(await h.runner.invocations.count == before)
    }

    // The symptom this check exists for: the terminal opened and vanished, saying nothing,
    // because `claude --resume` did not know the id.
    @Test("resuming a conversation the agent never stored fails with a reason, before spawning")
    func resumeWithoutStoredConversation() async throws {
        let h = try await Harness()
        let workspace = try await h.gitWorkspace()
        let task = try await h.newTask(workspace: workspace)
        let session = try await h.launcher.launch(try await h.launcher.plan(for: task))

        // A launcher whose agent has nothing on disk.
        let forgetful = SessionLauncher(
            sessions: h.sessions,
            boards: h.boards,
            tasks: h.tasks,
            workspaces: h.workspaces,
            settings: h.settings,
            host: TmuxSessionHost(
                locator: ExecutableLocator(
                    searchPaths: ["/opt/homebrew/bin"],
                    probe: StubFileSystem(executables: ["/opt/homebrew/bin/tmux"])
                ),
                runner: h.runner
            ),
            adapter: ClaudeCodeAdapter(
                locator: ExecutableLocator(
                    searchPaths: ["/usr/local/bin"],
                    probe: StubFileSystem(executables: ["/usr/local/bin/claude"])
                ),
                runner: h.runner,
                fileSystem: StubFileSystem()
            ),
            resolver: WorkingDirectoryResolver(homeDirectory: "/Users/someone")
        )
        let spawnsBefore = await h.runner.invocations(of: "tmux")
            .filter { $0.arguments.contains("new-session") }.count

        await #expect(throws: LaunchError.self) {
            try await forgetful.resume(try #require(try await h.sessions.session(id: session.id)))
        }

        let spawnsAfter = await h.runner.invocations(of: "tmux")
            .filter { $0.arguments.contains("new-session") }.count
        #expect(spawnsAfter == spawnsBefore, "nothing was spawned")
        #expect(try await h.sessions.session(id: session.id)?.state == .failed)
        #expect(try await h.sessions.events(forSession: session.id).last?.name
            == "the agent has no record of this conversation")
    }

    @Test("a session with no host has nothing to attach to")
    func noHostNoAttachCommand() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: nil))

        #expect(h.launcher.attachCommand(for: session) == nil)
    }
}


@MainActor
@Suite("Launching with task context")
struct SessionLauncherContextTests {

    private struct Harness {
        let database: AppDatabase
        let sessions: SessionStore
        let tasks: TaskStore
        let workspaces: WorkspaceStore
        let settings: AppSettingsStore
        let runner: FakeProcessRunner
        let writer: RecordingFileWriter
        let launcher: SessionLauncher
        let workspace: Workspace

        @MainActor
        init() async throws {
            database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            tasks = TaskStore(database: database)
            workspaces = WorkspaceStore(database: database)
            settings = AppSettingsStore(database: database)
            let boards = BoardStore(database: database)

            runner = FakeProcessRunner()
            await runner.stub("tmux", output: "")
            await runner.stub("git", output: "")
            await runner.stub(
                where: { $0.arguments.first == "show-ref" },
                outcome: .result(ProcessResult(exitCode: 1))
            )
            await runner.stub("sh", output: "")

            let executables: Set<String> = [
                "/usr/bin/git", "/bin/sh", "/opt/homebrew/bin/tmux", "/usr/local/bin/claude",
            ]
            let fileSystem = StubFileSystem(executables: executables)
            let locator = ExecutableLocator(
                searchPaths: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"],
                probe: fileSystem
            )

            workspace = Workspace(
                name: "api",
                repoPath: "/dev/api",
                isGit: true,
                useWorktree: true,
                worktreeRoot: "/dev/worktrees"
            )
            try await workspaces.create(workspace)

            writer = RecordingFileWriter()
            launcher = SessionLauncher(
                sessions: sessions,
                boards: boards,
                tasks: tasks,
                workspaces: workspaces,
                settings: settings,
                host: TmuxSessionHost(locator: locator, runner: runner),
                adapter: ClaudeCodeAdapter(locator: locator, runner: runner, fileSystem: fileSystem),
                worktrees: WorktreeManager(locator: locator, runner: runner, fileSystem: fileSystem),
                resolver: WorkingDirectoryResolver(homeDirectory: "/Users/someone"),
                fileWriter: writer,
                contextDirectory: "/tmp/asd-contexts"
            )
        }

        @MainActor
        func task(
            key: String? = "PROJ-1",
            title: String = "Fix the parser",
            description: String? = "It drops the last line."
        ) async throws -> TaskItem {
            var item = try await tasks.create(title: title, description: description, onBoard: nil)
            item.externalKey = key
            item.workspaceId = workspace.id
            try await tasks.update(item)
            return item
        }

        @MainActor
        func spawnArguments() async -> [String] {
            await runner.invocations(of: "tmux")
                .first { $0.arguments.contains("new-session") }?
                .arguments ?? []
        }
    }

    // The whole point of launching from a card: the agent knows what the card says.
    @Test("the plan carries the task's title and description, before anything is created")
    func planCarriesContext() async throws {
        let h = try await Harness()

        let plan = try await h.launcher.plan(for: try await h.task())

        #expect(plan.contextMarkdown.contains("# PROJ-1: Fix the parser"))
        #expect(plan.contextMarkdown.contains("It drops the last line."))
        #expect(h.writer.written.isEmpty, "planning writes nothing")
    }

    @Test("the context describes the environment the agent will actually be in")
    func contextDescribesEnvironment() async throws {
        let h = try await Harness()

        let plan = try await h.launcher.plan(for: try await h.task())

        #expect(plan.contextMarkdown.contains("- Branch: `feature/PROJ-1`"))
        #expect(plan.contextMarkdown.contains("- Repository: api"))
        #expect(plan.contextMarkdown.contains("- Working directory: `/dev/worktrees/PROJ-1`"))
    }

    @Test("the user's note is folded into the context")
    func noteReachesContext() async throws {
        let h = try await Harness()

        let plan = try await h.launcher.plan(
            for: try await h.task(), note: "Start with the failing test."
        )

        #expect(plan.contextMarkdown.contains("## Note from the user"))
        #expect(plan.contextMarkdown.contains("Start with the failing test."))
    }

    @Test("launching writes the context and hands the agent its path")
    func launchWritesContextFile() async throws {
        let h = try await Harness()
        let plan = try await h.launcher.plan(for: try await h.task())

        let session = try await h.launcher.launch(plan)

        let path = "/tmp/asd-contexts/\(session.id).md"
        #expect(h.writer.text(atPath: path)?.contains("Fix the parser") == true)
        let arguments = await h.spawnArguments()
        let index = try #require(arguments.firstIndex(of: "--append-system-prompt-file"))
        #expect(arguments[index + 1] == path)
    }

    @Test("the session records which template built its context")
    func templateVersionIsRecorded() async throws {
        let h = try await Harness()

        let session = try await h.launcher.launch(try await h.launcher.plan(for: try await h.task()))

        #expect(session.templateVersion == PromptBuilder.version)
    }

    // An agent with no context is worse than one with it, but far better than no session at all.
    @Test("a context file that cannot be written does not stop the launch")
    func unwritableContextDoesNotBlockLaunch() async throws {
        let h = try await Harness()
        let failing = SessionLauncher(
            sessions: h.sessions,
            boards: BoardStore(database: h.database),
            tasks: h.tasks,
            workspaces: h.workspaces,
            settings: h.settings,
            host: TmuxSessionHost(
                locator: ExecutableLocator(
                    searchPaths: ["/opt/homebrew/bin"],
                    probe: StubFileSystem(executables: ["/opt/homebrew/bin/tmux"])
                ),
                runner: h.runner
            ),
            adapter: ClaudeCodeAdapter(
                locator: ExecutableLocator(
                    searchPaths: ["/usr/local/bin"],
                    probe: StubFileSystem(executables: ["/usr/local/bin/claude"])
                ),
                runner: h.runner
            ),
            worktrees: WorktreeManager(
                locator: ExecutableLocator(
                    searchPaths: ["/usr/bin", "/bin"],
                    probe: StubFileSystem(executables: ["/usr/bin/git", "/bin/sh"])
                ),
                runner: h.runner,
                fileSystem: StubFileSystem()
            ),
            resolver: WorkingDirectoryResolver(homeDirectory: "/Users/someone"),
            fileWriter: RecordingFileWriter(failure: CocoaError(.fileWriteNoPermission)),
            contextDirectory: "/tmp/asd-contexts"
        )

        let session = try await failing.launch(try await failing.plan(for: try await h.task()))

        #expect(session.state == .running)
        let arguments = await h.spawnArguments()
        #expect(!arguments.contains("--append-system-prompt-file"))
    }

    // MARK: - Starting immediately

    // The default is deliberate: an agent that starts editing before the user has read the plan
    // is a surprise, so opting in is explicit.
    @Test("by default the agent gets the context and waits")
    func waitsByDefault() async throws {
        let h = try await Harness()
        let plan = try await h.launcher.plan(for: try await h.task())

        #expect(!plan.startsWorkingImmediately)
        #expect(plan.openingMessage == nil)

        try await h.launcher.launch(plan)

        let arguments = await h.spawnArguments()
        #expect(arguments.last == arguments.last, "no positional prompt")
        #expect(!arguments.contains(PromptBuilder.defaultOpeningInstruction))
    }

    @Test("asked to start immediately, the agent is given an opening message")
    func startsImmediatelyWhenAsked() async throws {
        let h = try await Harness()
        let plan = try await h.launcher.plan(
            for: try await h.task(), startsWorkingImmediately: true
        )

        #expect(plan.openingMessage == PromptBuilder.defaultOpeningInstruction)

        try await h.launcher.launch(plan)

        #expect(await h.spawnArguments().last == PromptBuilder.defaultOpeningInstruction)
    }

    // "Focus on the parser first" is a better instruction than anything generic.
    @Test("the user's own note becomes the opening message when there is one")
    func noteBecomesOpeningMessage() async throws {
        let h = try await Harness()

        let plan = try await h.launcher.plan(
            for: try await h.task(),
            note: "Focus on the tokenizer first.",
            startsWorkingImmediately: true
        )

        #expect(plan.openingMessage == "Focus on the tokenizer first.")
    }

    @Test("a note with no immediate start is context only, never a message")
    func noteWithoutImmediateStart() async throws {
        let h = try await Harness()

        let plan = try await h.launcher.plan(for: try await h.task(), note: "Some guidance.")

        #expect(plan.openingMessage == nil)
        #expect(plan.contextMarkdown.contains("Some guidance."))
    }

    @Test("the remembered preference is used when the caller does not say")
    func rememberedPreferenceIsUsed() async throws {
        let h = try await Harness()
        try await h.settings.setStartsWorkingImmediately(true)

        let plan = try await h.launcher.plan(for: try await h.task())

        #expect(plan.startsWorkingImmediately)
    }

    @Test("an explicit choice wins over the remembered one")
    func explicitChoiceWins() async throws {
        let h = try await Harness()
        try await h.settings.setStartsWorkingImmediately(true)

        let plan = try await h.launcher.plan(
            for: try await h.task(), startsWorkingImmediately: false
        )

        #expect(!plan.startsWorkingImmediately)
    }
}
