import Foundation

/// A starting point for a new board's columns.
///
/// Not the same thing as `board.context_template` or `workspace.branch_template` — those are text
/// templates for an agent. This is only the shape of the board, offered once at creation and
/// never referenced again: the columns are copied, not linked, so editing a board later cannot
/// be undone by a preset changing underneath it.
public struct BoardPreset: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let summary: String
    public let systemImage: String
    /// Column ids are spelled out rather than derived from the titles: they are written to
    /// `task.status`, so renaming a title in a later version must not move anyone's cards.
    public let columns: [BoardColumn]

    public init(
        id: String,
        name: String,
        summary: String,
        systemImage: String,
        columns: [BoardColumn]
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.systemImage = systemImage
        self.columns = columns
    }

    /// What a board gets when nobody chooses: the same three `BoardColumn.defaults` describes, so
    /// a board created this way stores no columns at all and follows the defaults.
    public static let basic = BoardPreset(
        id: "basic",
        name: "Basic",
        summary: "To Do, In Progress, Done.",
        systemImage: "square.stack",
        columns: BoardColumn.defaults
    )

    /// The workflow this app exists for: a queue an agent picks from, and a review step, because
    /// work an agent finished is not work a person has looked at.
    public static let delegation = BoardPreset(
        id: "delegation",
        name: "Delegation",
        summary: "A queue for agents, and a review step for what they finish.",
        systemImage: "person.badge.shield.checkmark",
        columns: [
            BoardColumn(id: "backlog", title: "Backlog"),
            BoardColumn(id: "ready", title: "Ready for Agent"),
            BoardColumn(id: "working", title: "Agent Working"),
            BoardColumn(id: "review", title: "Review"),
            BoardColumn(id: "done", title: "Done"),
        ]
    )

    /// For people who would rather build their own. One column, because a board with none has
    /// nowhere to put a card.
    public static let blank = BoardPreset(
        id: "blank",
        name: "Blank",
        summary: "One column to start from.",
        systemImage: "rectangle.dashed",
        columns: [BoardColumn(id: "todo", title: "To Do")]
    )

    public static let all: [BoardPreset] = [.basic, .delegation, .blank]
}
