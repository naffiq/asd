import Foundation

/// What the app learned about a folder the user picked.
public struct RepositoryInfo: Sendable, Equatable {
    /// The folder that was inspected, normalised.
    public var path: String
    public var isGitRepository: Bool
    /// Top level of the repository, which may sit above `path`.
    public var repositoryRoot: String?
    /// `nil` when HEAD is detached — there genuinely is no branch name.
    public var currentBranch: String?
    /// Where the repository's work usually starts from.
    public var defaultBranch: String?
    public var isDetachedHead: Bool

    public init(
        path: String,
        isGitRepository: Bool,
        repositoryRoot: String? = nil,
        currentBranch: String? = nil,
        defaultBranch: String? = nil,
        isDetachedHead: Bool = false
    ) {
        self.path = path
        self.isGitRepository = isGitRepository
        self.repositoryRoot = repositoryRoot
        self.currentBranch = currentBranch
        self.defaultBranch = defaultBranch
        self.isDetachedHead = isDetachedHead
    }

    /// True when the user picked a folder inside a repository rather than the repository itself.
    /// Worth offering to use the root instead — worktrees created from a subfolder land wrongly.
    public var isSubdirectoryOfRepository: Bool {
        guard let repositoryRoot else { return false }
        return repositoryRoot != path
    }

    /// Named after the repository when there is one, otherwise after the folder.
    public var suggestedName: String {
        ((repositoryRoot ?? path) as NSString).lastPathComponent
    }

    /// Worktrees go in a sibling directory, never inside the repository: a worktree nested in its
    /// own repo shows up as untracked clutter in every `git status`.
    public var suggestedWorktreeRoot: String? {
        guard let repositoryRoot else { return nil }
        let parent = (repositoryRoot as NSString).deletingLastPathComponent
        let name = (repositoryRoot as NSString).lastPathComponent
        return "\(parent)/.asd-worktrees/\(name)"
    }
}

/// Asks git what a folder is.
///
/// Never throws: an unreadable folder, a missing git, or a plain directory are all ordinary
/// answers here, not errors — a folder of notes is a legitimate workspace (spec §5).
public struct RepositoryProbe: Sendable {
    private let locator: ExecutableLocator
    private let runner: any ProcessRunning

    public init(
        locator: ExecutableLocator = ExecutableLocator(),
        runner: any ProcessRunning = SystemProcessRunner()
    ) {
        self.locator = locator
        self.runner = runner
    }

    public func inspect(path rawPath: String) async -> RepositoryInfo {
        let path = PathNormalizer.normalize(rawPath, home: NSHomeDirectory()) ?? rawPath

        guard
            let git = locator.locate("git"),
            let root = await output(git, ["rev-parse", "--show-toplevel"], in: path)
        else {
            return RepositoryInfo(path: path, isGitRepository: false)
        }

        // "HEAD" is what git prints for a detached checkout. Taking it as a branch name would
        // produce branches and worktrees literally called HEAD.
        let head = await output(git, ["rev-parse", "--abbrev-ref", "HEAD"], in: path)
        let isDetached = head == "HEAD" || head == nil
        let currentBranch = isDetached ? nil : head

        let originHead = await output(
            git, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: path
        )
        let defaultBranch = originHead.map { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : $0 }
            ?? currentBranch
            ?? "main"

        return RepositoryInfo(
            path: path,
            isGitRepository: true,
            repositoryRoot: root,
            currentBranch: currentBranch,
            defaultBranch: defaultBranch,
            isDetachedHead: isDetached
        )
    }

    /// Trimmed stdout of a successful command, or `nil` — a non-zero exit here always means
    /// "this question does not apply", never a failure worth surfacing.
    private func output(
        _ git: String,
        _ arguments: [String],
        in directory: String
    ) async -> String? {
        guard
            let result = try? await runner.run(
                ProcessInvocation(
                    executablePath: git,
                    arguments: arguments,
                    workingDirectory: directory
                )
            ),
            result.isSuccess
        else { return nil }

        let trimmed = result.trimmedOutput
        return trimmed.isEmpty ? nil : trimmed
    }
}
