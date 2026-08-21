import Foundation

/// What a session should be given: a directory, and a branch if there is one.
public struct WorktreePlan: Sendable, Equatable {
    public var path: String
    /// Nil when the agent works directly in the folder — a plain directory, or a workspace with
    /// worktrees switched off. A legitimate setup, not a degraded one (spec §5).
    public var branch: String?
    /// False when an existing worktree was reused, which is the common case for a task that is
    /// picked up again.
    public var isNewWorktree: Bool
    /// Whether the workspace's setup command ran. Only ever on a freshly created worktree.
    public var didRunSetup: Bool

    public init(
        path: String,
        branch: String? = nil,
        isNewWorktree: Bool = false,
        didRunSetup: Bool = false
    ) {
        self.path = path
        self.branch = branch
        self.isNewWorktree = isNewWorktree
        self.didRunSetup = didRunSetup
    }
}

public struct WorktreeRequest: Sendable, Equatable {
    public var repositoryPath: String
    public var isGitRepository: Bool
    /// From the workspace. False means work in `repositoryPath` itself.
    public var useWorktree: Bool
    /// Where worktrees are created. Defaults to a sibling of the repository.
    public var worktreeRoot: String?
    /// `feature/{key}` — `{key}` is replaced with the task key, or the session's short id when
    /// the task has none.
    public var branchTemplate: String?
    public var taskKey: String?
    public var sessionID: String
    /// Branched from here.
    public var defaultBranch: String
    /// Run once, in a new worktree only.
    public var setupCommand: String?

    public init(
        repositoryPath: String,
        isGitRepository: Bool = true,
        useWorktree: Bool = true,
        worktreeRoot: String? = nil,
        branchTemplate: String? = "feature/{key}",
        taskKey: String? = nil,
        sessionID: String,
        defaultBranch: String = "main",
        setupCommand: String? = nil
    ) {
        self.repositoryPath = repositoryPath
        self.isGitRepository = isGitRepository
        self.useWorktree = useWorktree
        self.worktreeRoot = worktreeRoot
        self.branchTemplate = branchTemplate
        self.taskKey = taskKey
        self.sessionID = sessionID
        self.defaultBranch = defaultBranch
        self.setupCommand = setupCommand
    }
}

public enum WorktreeError: Error, Equatable {
    case gitUnavailable
    /// A repository with no commits has nothing to branch from, so `git worktree add` refuses.
    /// Common on a repository that was just created — and a confusing failure if it surfaces as
    /// git's own "not a valid object name".
    case repositoryHasNoCommits(path: String)
    case createFailed(path: String, reason: String)
    case setupCommandFailed(command: String, reason: String)
    /// Spec §13.5: work that is not committed is never thrown away without being asked.
    case hasUncommittedChanges(path: String)
}

/// Creates and reuses git worktrees, one per task.
///
/// Deliberately tolerant: a folder that is not a repository, or a workspace with worktrees turned
/// off, is a supported setup rather than an error — notes, configs and experiments are legitimate
/// places to run an agent (spec §5).
public struct WorktreeManager: Sendable {
    private let locator: ExecutableLocator
    private let runner: any ProcessRunning
    private let fileSystem: any FileSystemReading

    public init(
        locator: ExecutableLocator = ExecutableLocator(),
        runner: any ProcessRunning = SystemProcessRunner(),
        fileSystem: any FileSystemReading = SystemFileSystem()
    ) {
        self.locator = locator
        self.runner = runner
        self.fileSystem = fileSystem
    }

    // MARK: - Preparing

    public func prepare(_ request: WorktreeRequest) async throws -> WorktreePlan {
        // Working in place: no branch, no worktree, nothing to create.
        guard request.isGitRepository, request.useWorktree else {
            return WorktreePlan(path: request.repositoryPath)
        }
        guard let git = locator.locate("git") else {
            throw WorktreeError.gitUnavailable
        }

        // Checked before anything else: `git worktree add -b <branch> <base>` fails outright when
        // the base does not exist, which is every repository that has not been committed to yet.
        guard try await hasCommits(git: git, repository: request.repositoryPath) else {
            throw WorktreeError.repositoryHasNoCommits(path: request.repositoryPath)
        }

        let branch = Self.branchName(for: request)
        let path = Self.worktreePath(for: request)

        // A task picked up again keeps the worktree it had, along with whatever is in it.
        //
        // Compared with symlinks resolved: git prints resolved paths, and on macOS `/tmp` and
        // `/var` are symlinks, so a raw string comparison makes an existing worktree look absent
        // and the next `worktree add` fails with "already exists".
        let resolved = fileSystem.resolvingSymlinks(atPath: path)
        let existing = try await existingWorktreePaths(git: git, repository: request.repositoryPath)
            .map { fileSystem.resolvingSymlinks(atPath: $0) }
        if existing.contains(resolved) {
            return WorktreePlan(path: path, branch: branch, isNewWorktree: false)
        }

        try await create(git: git, request: request, path: path, branch: branch)

        let didRunSetup = try await runSetupCommand(request.setupCommand, in: path)
        return WorktreePlan(path: path, branch: branch, isNewWorktree: true, didRunSetup: didRunSetup)
    }

    private func create(
        git: String,
        request: WorktreeRequest,
        path: String,
        branch: String
    ) async throws {
        let branchExists = try await branchExists(git: git, repository: request.repositoryPath, branch: branch)

        // `-b` on an existing branch fails outright; checking first means a task whose branch was
        // created elsewhere still gets a worktree.
        let arguments = branchExists
            ? ["worktree", "add", path, branch]
            : ["worktree", "add", path, "-b", branch, request.defaultBranch]

        let result = try await run(git, arguments, in: request.repositoryPath)
        guard result.isSuccess else {
            throw WorktreeError.createFailed(
                path: path,
                reason: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    /// Runs the workspace's setup command in a new worktree. Returns whether it ran.
    private func runSetupCommand(_ command: String?, in path: String) async throws -> Bool {
        guard let command, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            return false
        }
        guard let shell = locator.locate("sh") else { return false }

        let result = try await runner.run(
            ProcessInvocation(
                executablePath: shell,
                arguments: ["-c", command],
                workingDirectory: path
            )
        )
        guard result.isSuccess else {
            throw WorktreeError.setupCommandFailed(
                command: command,
                reason: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return true
    }

    // MARK: - Inspecting

    /// Whether anything in the worktree is unstaged, staged-but-uncommitted, or untracked.
    public func hasUncommittedChanges(at path: String) async throws -> Bool {
        guard let git = locator.locate("git") else { throw WorktreeError.gitUnavailable }

        let result = try await run(git, ["status", "--porcelain"], in: path)
        guard result.isSuccess else { return false }
        return !result.trimmedOutput.isEmpty
    }

    /// Whether the repository has anything to branch from.
    public func hasCommits(inRepository repository: String) async throws -> Bool {
        guard let git = locator.locate("git") else { throw WorktreeError.gitUnavailable }
        return try await hasCommits(git: git, repository: repository)
    }

    private func hasCommits(git: String, repository: String) async throws -> Bool {
        try await run(git, ["rev-parse", "--verify", "--quiet", "HEAD"], in: repository).isSuccess
    }

    public func worktreePaths(inRepository repository: String) async throws -> [String] {
        guard let git = locator.locate("git") else { throw WorktreeError.gitUnavailable }
        return try await existingWorktreePaths(git: git, repository: repository)
    }

    // MARK: - Removing

    /// Removes a worktree.
    ///
    /// Spec §13.5: uncommitted work is never discarded silently. Without `force` this refuses,
    /// and the caller is expected to have shown the user what would be lost.
    public func remove(path: String, inRepository repository: String, force: Bool = false) async throws {
        guard let git = locator.locate("git") else { throw WorktreeError.gitUnavailable }

        if !force, try await hasUncommittedChanges(at: path) {
            throw WorktreeError.hasUncommittedChanges(path: path)
        }

        var arguments = ["worktree", "remove", path]
        if force { arguments.append("--force") }

        let result = try await run(git, arguments, in: repository)
        guard result.isSuccess else {
            throw WorktreeError.createFailed(
                path: path,
                reason: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    // MARK: - Naming

    /// `feature/{key}` with `{key}` replaced. A task with no key falls back to the session's
    /// short id, so the branch is still unique and traceable.
    public static func branchName(for request: WorktreeRequest) -> String {
        let template = request.branchTemplate.flatMap { $0.isEmpty ? nil : $0 } ?? "feature/{key}"
        let key = slug(request.taskKey) ?? shortID(request.sessionID)
        return template.replacingOccurrences(of: "{key}", with: key)
    }

    /// `<worktreeRoot>/<key-or-short-id>`, defaulting to a sibling of the repository.
    ///
    /// Never inside the repository: a worktree nested in its own repo shows up as untracked
    /// clutter in every `git status`.
    public static func worktreePath(for request: WorktreeRequest) -> String {
        let name = slug(request.taskKey) ?? shortID(request.sessionID)
        let root = request.worktreeRoot.flatMap { $0.isEmpty ? nil : $0 }
            ?? defaultWorktreeRoot(forRepository: request.repositoryPath)
        return "\(root)/\(name)"
    }

    public static func defaultWorktreeRoot(forRepository repository: String) -> String {
        let parent = (repository as NSString).deletingLastPathComponent
        let name = (repository as NSString).lastPathComponent
        return "\(parent)/.asd-worktrees/\(name)"
    }

    /// The longest a slug taken from a task title may be. A branch named after a whole sentence
    /// is unusable at the command line and unreadable in `git branch`.
    static let maximumSlugLength = 40

    /// A branch and directory name safe for git and for the filesystem.
    static func slug(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value
            .map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }
            .reduce(into: "") { result, character in
                if character == "-", result.hasSuffix("-") || result.isEmpty { return }
                result.append(character)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        guard !cleaned.isEmpty else { return nil }

        guard cleaned.count > maximumSlugLength else { return cleaned }
        return String(cleaned.prefix(maximumSlugLength))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
    }

    public static func shortID(_ sessionID: String) -> String {
        String(sessionID.replacingOccurrences(of: "-", with: "").prefix(8))
    }

    // MARK: - git plumbing

    private func existingWorktreePaths(git: String, repository: String) async throws -> [String] {
        let result = try await run(git, ["worktree", "list", "--porcelain"], in: repository)
        guard result.isSuccess else { return [] }

        return result.standardOutput
            .split(separator: "\n")
            .compactMap { line in
                guard line.hasPrefix("worktree ") else { return nil }
                return String(line.dropFirst("worktree ".count))
            }
    }

    private func branchExists(git: String, repository: String, branch: String) async throws -> Bool {
        let result = try await run(
            git,
            ["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"],
            in: repository
        )
        return result.isSuccess
    }

    private func run(
        _ git: String,
        _ arguments: [String],
        in directory: String
    ) async throws -> ProcessResult {
        try await runner.run(
            ProcessInvocation(
                executablePath: git,
                arguments: arguments,
                workingDirectory: directory
            )
        )
    }
}
