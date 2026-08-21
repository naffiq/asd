import ASDTestSupport
import Testing
@testable import ASDCore

@Suite("RepositoryProbe")
struct RepositoryProbeTests {
    private static let gitPath = "/usr/bin/git"

    private func probe(
        gitInstalled: Bool = true,
        _ configure: (FakeProcessRunner) async -> Void = { _ in }
    ) async -> RepositoryProbe {
        let runner = FakeProcessRunner()
        await configure(runner)
        return RepositoryProbe(
            locator: ExecutableLocator(
                searchPaths: ["/usr/bin"],
                probe: StubFileSystem(executables: gitInstalled ? [Self.gitPath] : [])
            ),
            runner: runner
        )
    }

    /// A healthy repository checked out on `branch`, rooted at `root`.
    private func healthyRepository(
        root: String = "/dev/api",
        branch: String = "main",
        originHead: String? = "origin/main"
    ) -> (FakeProcessRunner) async -> Void {
        { runner in
            await runner.stub("git", arguments: ["rev-parse", "--show-toplevel"], output: root + "\n")
            await runner.stub("git", arguments: ["rev-parse", "--abbrev-ref", "HEAD"], output: branch + "\n")
            await runner.stub(
                "git",
                arguments: ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
                exitCode: originHead == nil ? 128 : 0,
                output: originHead.map { $0 + "\n" } ?? "",
                error: originHead == nil ? "fatal: ref refs/remotes/origin/HEAD is not a symbolic ref" : ""
            )
        }
    }

    @Test("a healthy repository reports its root, branch and default branch")
    func healthyRepo() async {
        let info = await probe(healthyRepository()).inspect(path: "/dev/api")

        #expect(info.isGitRepository)
        #expect(info.repositoryRoot == "/dev/api")
        #expect(info.currentBranch == "main")
        #expect(info.defaultBranch == "main")
        #expect(!info.isDetachedHead)
    }

    @Test("the default branch comes from origin's HEAD, not from what is checked out")
    func defaultBranchFromOrigin() async {
        let info = await probe(
            healthyRepository(branch: "feature/PROJ-1", originHead: "origin/develop")
        ).inspect(path: "/dev/api")

        #expect(info.currentBranch == "feature/PROJ-1")
        #expect(info.defaultBranch == "develop")
    }

    // A repo with no remote, or one that has never had `origin/HEAD` set, is completely ordinary.
    @Test("without an origin HEAD the default branch falls back to what is checked out")
    func defaultBranchFallsBackToCurrent() async {
        let info = await probe(
            healthyRepository(branch: "trunk", originHead: nil)
        ).inspect(path: "/dev/api")

        #expect(info.defaultBranch == "trunk")
    }

    // Mid-rebase or on a bare commit checkout, `--abbrev-ref HEAD` prints the literal "HEAD".
    // Treating that as a branch name would create `feature/HEAD` worktrees.
    @Test("a detached HEAD is recognised rather than taken as a branch name")
    func detachedHead() async {
        let info = await probe(
            healthyRepository(branch: "HEAD", originHead: "origin/main")
        ).inspect(path: "/dev/api")

        #expect(info.isDetachedHead)
        #expect(info.currentBranch == nil)
        #expect(info.defaultBranch == "main")
    }

    @Test("a detached HEAD with no origin still yields a usable default branch")
    func detachedHeadWithoutOrigin() async {
        let info = await probe(
            healthyRepository(branch: "HEAD", originHead: nil)
        ).inspect(path: "/dev/api")

        #expect(info.isDetachedHead)
        #expect(info.defaultBranch == "main", "falls back to the conventional name")
    }

    // Spec §5: a plain folder is a legitimate workspace for notes and configs, not an error.
    @Test("a folder that is not a repository is reported plainly, not as a failure")
    func plainFolder() async {
        let info = await probe({ runner in
            await runner.stub(
                "git",
                arguments: ["rev-parse", "--show-toplevel"],
                exitCode: 128,
                error: "fatal: not a git repository (or any of the parent directories): .git"
            )
        }).inspect(path: "/dev/notes")

        #expect(!info.isGitRepository)
        #expect(info.repositoryRoot == nil)
        #expect(info.currentBranch == nil)
        #expect(info.suggestedName == "notes")
    }

    @Test("without git installed every folder is treated as a plain folder")
    func gitNotInstalled() async {
        let info = await probe(gitInstalled: false).inspect(path: "/dev/api")

        #expect(!info.isGitRepository)
        #expect(info.suggestedName == "api")
    }

    // Picking `~/dev/api/packages/core` in the open panel should offer the repository, not the
    // subfolder — otherwise worktrees get created in the wrong place.
    @Test("picking a subdirectory reports the repository root above it")
    func subdirectoryReportsRoot() async {
        let info = await probe(healthyRepository(root: "/dev/api"))
            .inspect(path: "/dev/api/packages/core")

        #expect(info.repositoryRoot == "/dev/api")
        #expect(info.isSubdirectoryOfRepository)
        #expect(info.suggestedName == "api", "named after the repository, not the subfolder")
    }

    @Test("picking the repository root itself is not a subdirectory")
    func rootIsNotSubdirectory() async {
        let info = await probe(healthyRepository(root: "/dev/api")).inspect(path: "/dev/api")

        #expect(!info.isSubdirectoryOfRepository)
    }

    @Test("paths are normalised before use", arguments: ["/dev/api/", "  /dev/api  "])
    func normalisesPath(input: String) async {
        let info = await probe(healthyRepository()).inspect(path: input)

        #expect(info.path == "/dev/api")
    }

    @Test("git is asked about the folder the user picked, not about the process's own directory")
    func runsGitInTheChosenDirectory() async {
        let runner = FakeProcessRunner()
        await healthyRepository()(runner)
        let probe = RepositoryProbe(
            locator: ExecutableLocator(
                searchPaths: ["/usr/bin"],
                probe: StubFileSystem(executables: [Self.gitPath])
            ),
            runner: runner
        )

        _ = await probe.inspect(path: "/dev/api")

        let directories = await Set(runner.invocations.compactMap(\.workingDirectory))
        #expect(directories == ["/dev/api"])
    }

    @Test("a suggested worktree root sits beside the repository, not inside it")
    func suggestsWorktreeRootOutsideTheRepo() async {
        let info = await probe(healthyRepository(root: "/dev/api")).inspect(path: "/dev/api")

        #expect(info.suggestedWorktreeRoot == "/dev/.asd-worktrees/api")
    }

    @Test("a plain folder suggests no worktree root at all")
    func plainFolderHasNoWorktreeRoot() async {
        let info = await probe({ runner in
            await runner.stub("git", exitCode: 128, error: "fatal: not a git repository")
        }).inspect(path: "/dev/notes")

        #expect(info.suggestedWorktreeRoot == nil)
    }

    @Test("the probe turns straight into a workspace ready to save")
    func makesWorkspaceDefaults() async {
        let info = await probe(healthyRepository(root: "/dev/api", originHead: "origin/develop"))
            .inspect(path: "/dev/api")

        #expect(info.suggestedName == "api")
        #expect(info.defaultBranch == "develop")
        #expect(info.isGitRepository)
    }
}
