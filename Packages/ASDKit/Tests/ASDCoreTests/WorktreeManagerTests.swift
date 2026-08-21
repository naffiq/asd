import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

@Suite("WorktreeManager")
struct WorktreeManagerTests {
    private static let gitPath = "/usr/bin/git"
    private static let shellPath = "/bin/sh"

    private func makeManager(
        gitInstalled: Bool = true,
        _ configure: (FakeProcessRunner) async -> Void = { _ in }
    ) async -> (WorktreeManager, FakeProcessRunner) {
        let runner = FakeProcessRunner()
        // A clean repository with no worktrees and no matching branch — the state a first launch
        // meets. `show-ref --verify` exits non-zero when the branch is absent, so a blanket
        // success stub would make every branch look like it already exists.
        await runner.stub("git", output: "")
        await runner.stub(
            where: { $0.arguments.first == "show-ref" },
            outcome: .result(ProcessResult(exitCode: 1))
        )
        await runner.stub("sh", output: "")
        await configure(runner)
        let executables: Set<String> = gitInstalled
            ? [Self.gitPath, Self.shellPath]
            : [Self.shellPath]
        let manager = WorktreeManager(
            locator: ExecutableLocator(
                searchPaths: ["/usr/bin", "/bin"],
                probe: StubFileSystem(executables: executables)
            ),
            runner: runner,
            fileSystem: StubFileSystem(executables: executables)
        )
        return (manager, runner)
    }

    private func request(
        useWorktree: Bool = true,
        isGit: Bool = true,
        taskKey: String? = "PROJ-1",
        worktreeRoot: String? = "/dev/worktrees",
        branchTemplate: String? = "feature/{key}",
        setupCommand: String? = nil
    ) -> WorktreeRequest {
        WorktreeRequest(
            repositoryPath: "/dev/api",
            isGitRepository: isGit,
            useWorktree: useWorktree,
            worktreeRoot: worktreeRoot,
            branchTemplate: branchTemplate,
            taskKey: taskKey,
            sessionID: "11111111-2222-3333-4444-555555555555",
            defaultBranch: "main",
            setupCommand: setupCommand
        )
    }

    // MARK: - Working in place

    // Spec §5: a folder of notes or configs is a legitimate place to run an agent. Refusing, or
    // inventing a branch for it, would make a supported setup look broken.
    @Test("a folder that is not a repository is used as-is, with no branch")
    func plainFolder() async throws {
        let (manager, runner) = await makeManager()

        let plan = try await manager.prepare(request(isGit: false))

        #expect(plan == WorktreePlan(path: "/dev/api"))
        #expect(await runner.invocations.isEmpty, "nothing to ask git about")
    }

    @Test("a repository with worktrees switched off is used as-is")
    func worktreesDisabled() async throws {
        let (manager, runner) = await makeManager()

        let plan = try await manager.prepare(request(useWorktree: false))

        #expect(plan.path == "/dev/api")
        #expect(plan.branch == nil)
        #expect(await runner.invocations.isEmpty)
    }

    @Test("without git a worktree cannot be prepared, and that is explicit")
    func gitMissing() async throws {
        let (manager, _) = await makeManager(gitInstalled: false)

        await #expect(throws: WorktreeError.gitUnavailable) {
            try await manager.prepare(request())
        }
    }

    // MARK: - Creating

    @Test("a new worktree is created on a new branch, from the default branch")
    func createsNewWorktree() async throws {
        let (manager, runner) = await makeManager()

        let plan = try await manager.prepare(request())

        #expect(plan.path == "/dev/worktrees/PROJ-1")
        #expect(plan.branch == "feature/PROJ-1")
        #expect(plan.isNewWorktree)

        let add = try #require(await runner.invocations.first { $0.arguments.contains("add") })
        #expect(add.arguments == [
            "worktree", "add", "/dev/worktrees/PROJ-1", "-b", "feature/PROJ-1", "main",
        ])
        #expect(add.workingDirectory == "/dev/api")
    }

    // `git worktree add -b` fails outright if the branch is already there, so a task whose
    // branch was created elsewhere would never get a worktree.
    @Test("an existing branch is checked out rather than recreated")
    func reusesExistingBranch() async throws {
        let (manager, runner) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.first == "show-ref" },
                outcome: .result(ProcessResult(exitCode: 0))
            )
        }

        _ = try await manager.prepare(request())

        let add = try #require(await runner.invocations.first { $0.arguments.contains("add") })
        #expect(add.arguments == ["worktree", "add", "/dev/worktrees/PROJ-1", "feature/PROJ-1"])
    }

    // A task picked up again must land back in the worktree it already has, along with whatever
    // work is sitting in it.
    @Test("an existing worktree is reused, and nothing is created")
    func reusesExistingWorktree() async throws {
        let (manager, runner) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.first == "worktree" && $0.arguments[1] == "list" },
                outcome: .result(ProcessResult(exitCode: 0, standardOutput: """
                    worktree /dev/api
                    HEAD abc123
                    branch refs/heads/main

                    worktree /dev/worktrees/PROJ-1
                    HEAD def456
                    branch refs/heads/feature/PROJ-1

                    """))
            )
        }

        let plan = try await manager.prepare(request())

        #expect(plan.path == "/dev/worktrees/PROJ-1")
        #expect(!plan.isNewWorktree)
        #expect(await runner.invocations(of: "git").allSatisfy { !$0.arguments.contains("add") })
    }

    @Test("a failing creation reports what git said")
    func creationFailureIsReported() async throws {
        let (manager, _) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.contains("add") },
                outcome: .result(ProcessResult(exitCode: 128, standardError: "fatal: '/dev/worktrees/PROJ-1' already exists"))
            )
        }

        await #expect(throws: WorktreeError.self) {
            try await manager.prepare(request())
        }
    }

    // MARK: - Setup command

    @Test("the setup command runs in the new worktree")
    func setupCommandRuns() async throws {
        let (manager, runner) = await makeManager()

        let plan = try await manager.prepare(request(setupCommand: "npm install"))

        #expect(plan.didRunSetup)
        let setup = try #require(await runner.invocations(of: "sh").first)
        #expect(setup.arguments == ["-c", "npm install"])
        #expect(setup.workingDirectory == "/dev/worktrees/PROJ-1")
    }

    // Reinstalling dependencies every time a task is reopened would be slow and surprising.
    @Test("the setup command does not run again on a reused worktree")
    func setupCommandSkippedOnReuse() async throws {
        let (manager, runner) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.first == "worktree" && $0.arguments[1] == "list" },
                outcome: .result(ProcessResult(exitCode: 0, standardOutput: "worktree /dev/worktrees/PROJ-1\n"))
            )
        }

        let plan = try await manager.prepare(request(setupCommand: "npm install"))

        #expect(!plan.didRunSetup)
        #expect(await runner.invocations(of: "sh").isEmpty)
    }

    @Test("a blank setup command is not run", arguments: ["", "   "])
    func blankSetupCommandIsSkipped(command: String) async throws {
        let (manager, runner) = await makeManager()

        let plan = try await manager.prepare(request(setupCommand: command))

        #expect(!plan.didRunSetup)
        #expect(await runner.invocations(of: "sh").isEmpty)
    }

    @Test("a failing setup command is reported rather than passed over")
    func setupCommandFailureIsReported() async throws {
        let (manager, _) = await makeManager { runner in
            await runner.stub("sh", exitCode: 1, error: "npm: command not found")
        }

        await #expect(throws: WorktreeError.self) {
            try await manager.prepare(request(setupCommand: "npm install"))
        }
    }

    // MARK: - Naming

    @Test(
        "branch names come from the template",
        arguments: [
            ("feature/{key}", "PROJ-1", "feature/PROJ-1"),
            ("{key}", "PROJ-1", "PROJ-1"),
            ("agent/{key}-wip", "PROJ-1", "agent/PROJ-1-wip"),
        ]
    )
    func branchTemplates(template: String, key: String, expected: String) {
        let name = WorktreeManager.branchName(
            for: request(taskKey: key, branchTemplate: template)
        )

        #expect(name == expected)
    }

    @Test("a task with no key falls back to the session's short id, so branches stay unique")
    func branchWithoutKey() {
        let name = WorktreeManager.branchName(for: request(taskKey: nil))

        #expect(name == "feature/11111111")
    }

    @Test("a key with characters git dislikes is cleaned up")
    func branchWithAwkwardKey() {
        let name = WorktreeManager.branchName(for: request(taskKey: "feat: add ~stuff~"))

        #expect(name == "feature/feat-add-stuff")
    }

    @Test("a blank template falls back to the default rather than producing an empty branch")
    func blankTemplate() {
        #expect(
            WorktreeManager.branchName(for: request(branchTemplate: "")) == "feature/PROJ-1"
        )
        #expect(
            WorktreeManager.branchName(for: request(branchTemplate: nil)) == "feature/PROJ-1"
        )
    }

    // A worktree nested inside its own repository shows up as untracked clutter in every
    // `git status`, so the default root is a sibling.
    @Test("the default worktree root sits beside the repository, never inside it")
    func defaultWorktreeRoot() {
        let path = WorktreeManager.worktreePath(for: request(worktreeRoot: nil))

        #expect(path == "/dev/.asd-worktrees/api/PROJ-1")
        #expect(!path.hasPrefix("/dev/api/"))
    }

    @Test("a configured worktree root is used verbatim")
    func configuredWorktreeRoot() {
        #expect(
            WorktreeManager.worktreePath(for: request(worktreeRoot: "/elsewhere"))
                == "/elsewhere/PROJ-1"
        )
    }

    // MARK: - Removing

    // Spec §13.5, the rule with the highest cost of being wrong: work that is not committed is
    // never thrown away without being asked.
    @Test("a worktree with uncommitted changes is not removed")
    func refusesToRemoveDirtyWorktree() async throws {
        let (manager, runner) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.first == "status" },
                outcome: .result(ProcessResult(exitCode: 0, standardOutput: " M src/main.swift\n"))
            )
        }

        await #expect(throws: WorktreeError.hasUncommittedChanges(path: "/dev/worktrees/PROJ-1")) {
            try await manager.remove(path: "/dev/worktrees/PROJ-1", inRepository: "/dev/api")
        }
        #expect(await runner.invocations(of: "git").allSatisfy { !$0.arguments.contains("remove") })
    }

    @Test("untracked files count as uncommitted work")
    func untrackedFilesCount() async throws {
        let (manager, _) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.first == "status" },
                outcome: .result(ProcessResult(exitCode: 0, standardOutput: "?? notes.md\n"))
            )
        }

        #expect(try await manager.hasUncommittedChanges(at: "/dev/worktrees/PROJ-1"))
    }

    @Test("a clean worktree is removed without argument")
    func removesCleanWorktree() async throws {
        let (manager, runner) = await makeManager()

        try await manager.remove(path: "/dev/worktrees/PROJ-1", inRepository: "/dev/api")

        let remove = try #require(await runner.invocations.first { $0.arguments.contains("remove") })
        #expect(remove.arguments == ["worktree", "remove", "/dev/worktrees/PROJ-1"])
    }

    @Test("with explicit confirmation a dirty worktree is removed")
    func forceRemovesDirtyWorktree() async throws {
        let (manager, runner) = await makeManager { runner in
            await runner.stub(
                where: { $0.arguments.first == "status" },
                outcome: .result(ProcessResult(exitCode: 0, standardOutput: " M src/main.swift\n"))
            )
        }

        try await manager.remove(
            path: "/dev/worktrees/PROJ-1", inRepository: "/dev/api", force: true
        )

        let remove = try #require(await runner.invocations.first { $0.arguments.contains("remove") })
        #expect(remove.arguments.contains("--force"))
    }
}
