import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

/// Runs against real `git`.
///
/// Worktree handling is where a wrong assumption costs the most: spec §13.5 forbids discarding
/// uncommitted work, and only a real repository can prove the check actually sees it.
@Suite("WorktreeManager against real git", .tags(.contract))
struct WorktreeManagerContractTests {

    private struct Repository {
        let root: String
        let container: String
        private let runner = SystemProcessRunner()

        init() async throws {
            container = FileManager.default.temporaryDirectory
                .appendingPathComponent("asd-wt-\(UUID().uuidString)").path
            root = "\(container)/api"
            try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

            try await git("init", "-q", "-b", "main")
            try await git("config", "user.email", "test@example.com")
            try await git("config", "user.name", "Test")
            FileManager.default.createFile(atPath: "\(root)/README.md", contents: Data("hi".utf8))
            try await git("add", ".")
            try await git("commit", "-qm", "initial")
        }

        @discardableResult
        func git(_ arguments: String..., in directory: String? = nil) async throws -> ProcessResult {
            try await runner.run(
                ProcessInvocation(
                    executablePath: ExecutableLocator().locate("git")!,
                    arguments: arguments,
                    workingDirectory: directory ?? root
                )
            )
        }

        func cleanUp() {
            try? FileManager.default.removeItem(atPath: container)
        }

        func request(
            taskKey: String? = "PROJ-1",
            setupCommand: String? = nil,
            useWorktree: Bool = true
        ) -> WorktreeRequest {
            WorktreeRequest(
                repositoryPath: root,
                isGitRepository: true,
                useWorktree: useWorktree,
                worktreeRoot: "\(container)/worktrees",
                branchTemplate: "feature/{key}",
                taskKey: taskKey,
                sessionID: "11111111-2222-3333-4444-555555555555",
                defaultBranch: "main",
                setupCommand: setupCommand
            )
        }
    }

    @Test("a worktree is really created, on a real branch")
    func createsWorktree() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()

        let plan = try await manager.prepare(repo.request())

        #expect(plan.isNewWorktree)
        #expect(FileManager.default.fileExists(atPath: plan.path))
        #expect(FileManager.default.fileExists(atPath: "\(plan.path)/README.md"))

        let branch = try await repo.git("rev-parse", "--abbrev-ref", "HEAD", in: plan.path)
        #expect(branch.trimmedOutput == "feature/PROJ-1")
    }

    @Test("preparing the same task twice lands in the same worktree, untouched")
    func reusesWorktree() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()

        let first = try await manager.prepare(repo.request())
        // Work in progress that must survive the second call.
        FileManager.default.createFile(
            atPath: "\(first.path)/in-progress.txt", contents: Data("wip".utf8)
        )

        let second = try await manager.prepare(repo.request())

        #expect(second.path == first.path)
        #expect(!second.isNewWorktree)
        #expect(FileManager.default.fileExists(atPath: "\(first.path)/in-progress.txt"))
    }

    @Test("a branch that already exists is checked out instead of being recreated")
    func existingBranchIsReused() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        try await repo.git("branch", "feature/PROJ-1")

        let plan = try await WorktreeManager().prepare(repo.request())

        #expect(plan.branch == "feature/PROJ-1")
        let branch = try await repo.git("rev-parse", "--abbrev-ref", "HEAD", in: plan.path)
        #expect(branch.trimmedOutput == "feature/PROJ-1")
    }

    @Test("the setup command really runs inside the new worktree")
    func setupCommandRuns() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }

        let plan = try await WorktreeManager()
            .prepare(repo.request(setupCommand: "echo ready > setup-marker.txt"))

        #expect(plan.didRunSetup)
        #expect(FileManager.default.fileExists(atPath: "\(plan.path)/setup-marker.txt"))
    }

    // MARK: - Uncommitted work (spec §13.5)

    @Test("a modified file is seen as uncommitted work")
    func detectsModifiedFile() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()
        let plan = try await manager.prepare(repo.request())

        #expect(try await manager.hasUncommittedChanges(at: plan.path) == false)

        try "changed".write(toFile: "\(plan.path)/README.md", atomically: true, encoding: .utf8)

        #expect(try await manager.hasUncommittedChanges(at: plan.path))
    }

    @Test("an untracked file counts as uncommitted work")
    func detectsUntrackedFile() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()
        let plan = try await manager.prepare(repo.request())

        FileManager.default.createFile(atPath: "\(plan.path)/scratch.md", contents: Data("x".utf8))

        #expect(try await manager.hasUncommittedChanges(at: plan.path))
    }

    // The rule with the highest cost of being wrong.
    @Test("a worktree holding uncommitted work is not removed, and survives the attempt")
    func refusesToRemoveDirtyWorktree() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()
        let plan = try await manager.prepare(repo.request())
        FileManager.default.createFile(
            atPath: "\(plan.path)/precious.txt", contents: Data("hours of work".utf8)
        )

        await #expect(throws: WorktreeError.self) {
            try await manager.remove(path: plan.path, inRepository: repo.root)
        }

        #expect(FileManager.default.fileExists(atPath: "\(plan.path)/precious.txt"))
    }

    @Test("a clean worktree is removed, and git stops listing it")
    func removesCleanWorktree() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()
        let plan = try await manager.prepare(repo.request())

        try await manager.remove(path: plan.path, inRepository: repo.root)

        #expect(!FileManager.default.fileExists(atPath: plan.path))
        let remaining = try await manager.worktreePaths(inRepository: repo.root)
        #expect(!remaining.contains(plan.path))
    }

    @Test("with explicit confirmation a dirty worktree really is removed")
    func forceRemovesDirtyWorktree() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()
        let plan = try await manager.prepare(repo.request())
        FileManager.default.createFile(atPath: "\(plan.path)/scratch.md", contents: Data("x".utf8))

        try await manager.remove(path: plan.path, inRepository: repo.root, force: true)

        #expect(!FileManager.default.fileExists(atPath: plan.path))
    }

    // MARK: - Working in place

    @Test("with worktrees switched off the repository itself is used, and none is created")
    func worktreesDisabled() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()

        let plan = try await manager.prepare(repo.request(useWorktree: false))

        #expect(plan.path == repo.root)
        #expect(plan.branch == nil)
        #expect(try await manager.worktreePaths(inRepository: repo.root).count == 1)
    }

    @Test("two tasks in one repository get two separate worktrees")
    func separateWorktreesPerTask() async throws {
        let repo = try await Repository()
        defer { repo.cleanUp() }
        let manager = WorktreeManager()

        let first = try await manager.prepare(repo.request(taskKey: "PROJ-1"))
        let second = try await manager.prepare(repo.request(taskKey: "PROJ-2"))

        #expect(first.path != second.path)
        #expect(first.branch != second.branch)
        let paths = try await manager.worktreePaths(inRepository: repo.root)
        #expect(paths.count == 3, "the repository itself plus two worktrees")
    }
}

/// The case that stopped launches dead: a repository that has been created but never committed to.
@Suite("Worktrees on a repository with no commits", .tags(.contract))
struct WorktreeUnbornHeadContractTests {

    private func emptyRepository() throws -> String {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-empty-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }

    @Test("a repository with no commits is recognised as such")
    func detectsUnbornHead() async throws {
        let root = try emptyRepository()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let git = ExecutableLocator().locate("git")!
        _ = try await SystemProcessRunner().run(
            ProcessInvocation(executablePath: git, arguments: ["init", "-q", "-b", "main"],
                              workingDirectory: root)
        )

        #expect(try await WorktreeManager().hasCommits(inRepository: root) == false)
    }

    // Without this the launch fails deep inside git with "not a valid object name: 'main'", which
    // tells the user nothing about what to do.
    @Test("preparing a worktree there fails with a reason the UI can explain")
    func failsWithAClearReason() async throws {
        let root = try emptyRepository()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let git = ExecutableLocator().locate("git")!
        _ = try await SystemProcessRunner().run(
            ProcessInvocation(executablePath: git, arguments: ["init", "-q", "-b", "main"],
                              workingDirectory: root)
        )

        await #expect(throws: WorktreeError.repositoryHasNoCommits(path: root)) {
            try await WorktreeManager().prepare(
                WorktreeRequest(
                    repositoryPath: root,
                    taskKey: "PROJ-1",
                    sessionID: "11111111-2222-3333-4444-555555555555"
                )
            )
        }
    }

    // Spec §5: working in place is a supported setup, and it is exactly the way out here.
    @Test("the same repository can still be worked in directly")
    func workingInPlaceStillWorks() async throws {
        let root = try emptyRepository()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let git = ExecutableLocator().locate("git")!
        _ = try await SystemProcessRunner().run(
            ProcessInvocation(executablePath: git, arguments: ["init", "-q", "-b", "main"],
                              workingDirectory: root)
        )

        let plan = try await WorktreeManager().prepare(
            WorktreeRequest(repositoryPath: root, useWorktree: false, sessionID: "s1")
        )

        #expect(plan.path == root)
        #expect(plan.branch == nil)
    }

    @Test("a repository with a commit is unaffected")
    func repositoryWithCommitsIsFine() async throws {
        let root = try emptyRepository()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let git = ExecutableLocator().locate("git")!
        let runner = SystemProcessRunner()
        for arguments in [
            ["init", "-q", "-b", "main"],
            ["config", "user.email", "t@e.com"],
            ["config", "user.name", "T"],
            ["commit", "-q", "--allow-empty", "-m", "initial"],
        ] {
            _ = try await runner.run(
                ProcessInvocation(executablePath: git, arguments: arguments, workingDirectory: root)
            )
        }

        #expect(try await WorktreeManager().hasCommits(inRepository: root))
    }
}
