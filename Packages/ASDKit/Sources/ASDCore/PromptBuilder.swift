import Foundation

/// Everything the agent should know about the task it is being launched for.
public struct PromptContext: Sendable, Equatable {
    public var taskKey: String?
    public var title: String
    public var description: String?
    /// Acceptance criteria, when the source has them. Filled in from Jira in M5.
    public var acceptanceCriteria: String?
    /// Most recent comments, oldest first. From Jira in M5.
    public var comments: [String]
    public var branch: String?
    public var repositoryName: String?
    public var workingDirectory: String?
    public var externalURL: String?
    /// One line the user added in the launch dialog.
    public var note: String?

    public init(
        taskKey: String? = nil,
        title: String,
        description: String? = nil,
        acceptanceCriteria: String? = nil,
        comments: [String] = [],
        branch: String? = nil,
        repositoryName: String? = nil,
        workingDirectory: String? = nil,
        externalURL: String? = nil,
        note: String? = nil
    ) {
        self.taskKey = taskKey
        self.title = title
        self.description = description
        self.acceptanceCriteria = acceptanceCriteria
        self.comments = comments
        self.branch = branch
        self.repositoryName = repositoryName
        self.workingDirectory = workingDirectory
        self.externalURL = externalURL
        self.note = note
    }
}

/// Assembles the markdown handed to the agent as its system prompt (spec §8).
///
/// Deliberately a pure function: this is the main lever on how well an agent does its job, it
/// will be edited often, and the only way to see what changed is to assert on the output.
///
/// Editable, versioned templates stored per board arrive in M6; `version` is already recorded on
/// the session so a change is traceable afterwards.
public enum PromptBuilder {
    /// Bumped whenever the built-in template changes. Stored in `session.template_version`.
    public static let version = 1

    /// What the agent is told to do first when the user asks it to start working immediately.
    public static let defaultOpeningInstruction =
        "Start working on the task described in your context. Ask before doing anything destructive."

    public static func build(_ context: PromptContext) -> String {
        var sections: [String] = []

        sections.append(heading(context))

        if let body = trimmed(context.description) {
            sections.append(body)
        }

        // Empty headings are worse than absent ones: they read as "there are no acceptance
        // criteria" when the truth is that this source does not carry them at all.
        if let criteria = trimmed(context.acceptanceCriteria) {
            sections.append("## Acceptance criteria\n\n\(criteria)")
        }

        if !context.comments.isEmpty {
            let list = context.comments
                .compactMap(trimmed)
                .map { "- \($0)" }
                .joined(separator: "\n")
            if !list.isEmpty {
                sections.append("## Recent comments\n\n\(list)")
            }
        }

        if let environment = environmentSection(context) {
            sections.append(environment)
        }

        if let note = trimmed(context.note) {
            sections.append("## Note from the user\n\n\(note)")
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    private static func heading(_ context: PromptContext) -> String {
        let title = trimmed(context.title) ?? "Untitled task"
        guard let key = trimmed(context.taskKey) else { return "# Task: \(title)" }
        return "# \(key): \(title)"
    }

    private static func environmentSection(_ context: PromptContext) -> String? {
        var lines: [String] = []
        if let branch = trimmed(context.branch) { lines.append("- Branch: `\(branch)`") }
        if let repository = trimmed(context.repositoryName) {
            lines.append("- Repository: \(repository)")
        }
        if let directory = trimmed(context.workingDirectory) {
            lines.append("- Working directory: `\(directory)`")
        }
        if let url = trimmed(context.externalURL) { lines.append("- Source: \(url)") }

        guard !lines.isEmpty else { return nil }
        return "## Environment\n\n" + lines.joined(separator: "\n")
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}
