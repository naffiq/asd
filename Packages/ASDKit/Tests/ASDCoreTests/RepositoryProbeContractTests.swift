import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

/// Proves the probe against real `git`. The hermetic tests assert on output we believe git
/// produces; these confirm it actually does.
@Suite("RepositoryProbe against real git", .tags(.contract))
struct RepositoryProbeContractTests {

    /// A throwaway repository with one commit, removed when the test finishes.
    private struct TemporaryRepository: ~Copyable {
        let root: String
        private let runner = SystemProcessRunner()

        init() async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("asd-repo-\(UUID().uuidString)")
                .path
            try FileManager.default.createDirectory(
                atPath: root, withIntermediateDirectories: true
            )
            try await git("init", "-q", "-b", "main")
            try await git("config", "user.email", "test@example.com")
            try await git("config", "user.name", "Test")
            FileManager.default.createFile(atPath: "\(root)/README.md", contents: Data("hi".utf8))
            try await git("add", ".")
            try await git("commit", "-qm", "initial")
        }

        @discardableResult
        func git(_ arguments: String...) async throws -> ProcessResult {
            let git = ExecutableLocator().locate("git")!
            return try await runner.run(
                ProcessInvocation(executablePath: git, arguments: arguments, workingDirectory: root)
            )
        }

        deinit {
            try? FileManager.default.removeItem(atPath: root)
        }
    }

    @Test("recognises a real repository and reads its branch")
    func realRepository() async throws {
        let repo = try await TemporaryRepository()

        let info = await RepositoryProbe().inspect(path: repo.root)

        #expect(info.isGitRepository)
        #expect(info.currentBranch == "main")
        #expect(!info.isDetachedHead)
        // macOS reports /var and /private/var for the same place; compare the last component.
        #expect(info.suggestedName == (repo.root as NSString).lastPathComponent)
    }

    @Test("a repository with no remote still yields a default branch")
    func noRemote() async throws {
        let repo = try await TemporaryRepository()

        let info = await RepositoryProbe().inspect(path: repo.root)

        #expect(info.defaultBranch == "main")
    }

    @Test("a real detached HEAD is recognised")
    func realDetachedHead() async throws {
        let repo = try await TemporaryRepository()
        let sha = try await repo.git("rev-parse", "HEAD").trimmedOutput
        try await repo.git("checkout", "-q", sha)

        let info = await RepositoryProbe().inspect(path: repo.root)

        #expect(info.isDetachedHead)
        #expect(info.currentBranch == nil)
        #expect(info.defaultBranch == "main", "falls back rather than inventing a branch")
    }

    @Test("a subdirectory resolves to the repository root above it")
    func realSubdirectory() async throws {
        let repo = try await TemporaryRepository()
        let nested = "\(repo.root)/packages/core"
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)

        let info = await RepositoryProbe().inspect(path: nested)

        #expect(info.isSubdirectoryOfRepository)
        #expect(info.repositoryRoot?.hasSuffix((repo.root as NSString).lastPathComponent) == true)
    }

    @Test("a plain folder outside any repository is reported as a plain folder")
    func realPlainFolder() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let info = await RepositoryProbe().inspect(path: folder.path)

        #expect(!info.isGitRepository)
        #expect(info.suggestedWorktreeRoot == nil)
    }
}
