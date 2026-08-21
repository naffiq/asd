import Foundation

/// Just enough of a workspace to resolve a path and explain the choice.
public struct WorkspaceReference: Sendable, Equatable {
    public var id: String
    public var name: String
    public var repoPath: String

    public init(id: String, name: String, repoPath: String) {
        self.id = id
        self.name = name
        self.repoPath = repoPath
    }
}

/// Everything the resolver is allowed to look at, gathered by the caller.
///
/// A plain value rather than a database query so the rules stay a pure function: the ordering in
/// spec §5 is the part that must never quietly change, and this is how it stays pinned.
public struct WorkingDirectoryInputs: Sendable, Equatable {
    /// Picked in the launch dialog. Applies to this session only.
    public var userChoice: String?
    /// `task.working_dir_override` — an arbitrary path set on the task.
    public var taskWorkingDirectoryOverride: String?
    /// `task.workspace_id`.
    public var taskWorkspace: WorkspaceReference?
    /// `board.default_workspace_id`.
    public var boardDefaultWorkspace: WorkspaceReference?
    /// Used only to phrase the provenance label.
    public var boardTitle: String?
    /// The global default from settings.
    public var globalDefaultWorkspace: WorkspaceReference?
    /// Where this task's existing sessions live, so a move can be pointed out.
    public var existingSessionPaths: [String]

    public init(
        userChoice: String? = nil,
        taskWorkingDirectoryOverride: String? = nil,
        taskWorkspace: WorkspaceReference? = nil,
        boardDefaultWorkspace: WorkspaceReference? = nil,
        boardTitle: String? = nil,
        globalDefaultWorkspace: WorkspaceReference? = nil,
        existingSessionPaths: [String] = []
    ) {
        self.userChoice = userChoice
        self.taskWorkingDirectoryOverride = taskWorkingDirectoryOverride
        self.taskWorkspace = taskWorkspace
        self.boardDefaultWorkspace = boardDefaultWorkspace
        self.boardTitle = boardTitle
        self.globalDefaultWorkspace = globalDefaultWorkspace
        self.existingSessionPaths = existingSessionPaths
    }
}

public struct WorkingDirectoryResolution: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case userChoice
        case taskOverride
        case taskWorkspace(workspaceName: String)
        case boardDefault(workspaceName: String, boardTitle: String?)
        case globalDefault(workspaceName: String)
    }

    /// Worth saying out loud next to the path, but never a reason to stop.
    public enum Warning: Sendable, Equatable {
        /// The agent would run in the home folder itself, with reach over everything in it.
        case isHomeDirectory
        /// The task already has sessions somewhere else; this one will not join them.
        case existingSessionsElsewhere(paths: [String])
    }

    public var path: String
    public var source: Source
    public var warnings: [Warning]

    public init(path: String, source: Source, warnings: [Warning] = []) {
        self.path = path
        self.source = source
        self.warnings = warnings
    }

    /// One line for the launch dialog, directly under the path.
    public var provenance: String {
        switch source {
        case .userChoice:
            "chosen for this session"
        case .taskOverride:
            "path set on this task"
        case .taskWorkspace(let name):
            "workspace \(name), set on this task"
        case .boardDefault(let name, let board):
            board.map { "default of board \($0): workspace \(name)" }
                ?? "board default: workspace \(name)"
        case .globalDefault(let name):
            "global default: workspace \(name)"
        }
    }
}

public enum WorkingDirectoryOutcome: Sendable, Equatable {
    case resolved(WorkingDirectoryResolution)
    /// Nothing in the chain produced a path. Spec §13.13: ask, never guess.
    case needsUserChoice

    public var resolution: WorkingDirectoryResolution? {
        if case .resolved(let resolution) = self { return resolution }
        return nil
    }

    public var path: String? { resolution?.path }
}

/// Decides where an agent will open, and says why.
///
/// Spec §5: from the specific to the general, first value found wins. When nothing is found the
/// answer is a question for the user — substituting `~` would hand an agent the entire home
/// directory (§13.13).
public struct WorkingDirectoryResolver: Sendable {
    private let homeDirectory: String

    public init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = PathNormalizer.normalize(homeDirectory, home: homeDirectory) ?? homeDirectory
    }

    public func resolve(_ inputs: WorkingDirectoryInputs) -> WorkingDirectoryOutcome {
        guard let (path, source) = firstMatch(in: inputs) else {
            return .needsUserChoice
        }

        return .resolved(
            WorkingDirectoryResolution(
                path: path,
                source: source,
                warnings: warnings(for: path, inputs: inputs)
            )
        )
    }

    /// The chain from spec §5, in order. A blank value is not a match — a cleared override or a
    /// workspace saved with an empty path must fall through rather than resolve to nothing.
    private func firstMatch(
        in inputs: WorkingDirectoryInputs
    ) -> (String, WorkingDirectoryResolution.Source)? {
        if let path = normalized(inputs.userChoice) {
            return (path, .userChoice)
        }
        if let path = normalized(inputs.taskWorkingDirectoryOverride) {
            return (path, .taskOverride)
        }
        if let workspace = inputs.taskWorkspace, let path = normalized(workspace.repoPath) {
            return (path, .taskWorkspace(workspaceName: workspace.name))
        }
        if let workspace = inputs.boardDefaultWorkspace, let path = normalized(workspace.repoPath) {
            return (path, .boardDefault(workspaceName: workspace.name, boardTitle: inputs.boardTitle))
        }
        if let workspace = inputs.globalDefaultWorkspace, let path = normalized(workspace.repoPath) {
            return (path, .globalDefault(workspaceName: workspace.name))
        }
        return nil
    }

    private func warnings(
        for path: String,
        inputs: WorkingDirectoryInputs
    ) -> [WorkingDirectoryResolution.Warning] {
        var warnings: [WorkingDirectoryResolution.Warning] = []

        if path == homeDirectory {
            warnings.append(.isHomeDirectory)
        }

        // Compare normalised, so a stored path with a trailing slash is not mistaken for a move.
        var seen = Set<String>()
        let elsewhere = inputs.existingSessionPaths
            .compactMap(normalized)
            .filter { $0 != path && seen.insert($0).inserted }
        if !elsewhere.isEmpty {
            warnings.append(.existingSessionsElsewhere(paths: elsewhere))
        }

        return warnings
    }

    private func normalized(_ path: String?) -> String? {
        PathNormalizer.normalize(path, home: homeDirectory)
    }
}

enum PathNormalizer {
    /// Trims, expands a leading `~`, and drops a trailing slash. Returns `nil` for blank input so
    /// callers can treat "set to nothing" and "not set" identically.
    static func normalize(_ path: String?, home: String) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }

        var expanded = trimmed
        if expanded == "~" {
            expanded = home
        } else if expanded.hasPrefix("~/") {
            expanded = home + String(expanded.dropFirst(1))
        }

        while expanded.count > 1, expanded.hasSuffix("/") {
            expanded.removeLast()
        }
        return expanded
    }
}
