import ASDCore
import Foundation
import GRDB

// Projects and notes. Split out of `Records.swift` because they arrived together in v3 and read
// as one concept; the conventions are the same — snake_case in SQL, spelled-out `CodingKeys`.

// MARK: - Project

/// A project gathers boards and holds notes.
///
/// It references its boards rather than owning them, exactly as a board references its tasks: a
/// board can matter to several projects at once, and deleting a project leaves every board alone.
public struct Project: Codable, Identifiable, Sendable, Equatable,
                       FetchableRecord, PersistableRecord {
    public static let databaseTableName = "project"

    public var id: String
    public var title: String
    /// One line about what the project is, shown under its title.
    public var summary: String?
    public var position: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        summary: String? = nil,
        position: Int = 0,
        createdAt: Date = .storableNow
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.position = position
        self.createdAt = createdAt.truncatedToStorablePrecision
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case title
        case summary
        case position
        case createdAt = "created_at"
    }
}

/// Membership of a board in a project. Deleting one of these unlinks; it never deletes a board.
public struct ProjectBoard: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "project_board"

    public var projectId: String
    public var boardId: String
    public var position: Int?

    public init(projectId: String, boardId: String, position: Int? = nil) {
        self.projectId = projectId
        self.boardId = boardId
        self.position = position
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case projectId = "project_id"
        case boardId = "board_id"
        case position
    }
}

// MARK: - Note

/// A note under a project, optionally nested under another note.
///
/// Conforms to `HierarchyItem` so the tree is built by the pure code in `ASDCore` — the nesting
/// rules (no cycles, nothing invisible) are worth testing without a database in the way.
public struct Note: Codable, Identifiable, Sendable, Equatable,
                    FetchableRecord, PersistableRecord, HierarchyItem {
    public static let databaseTableName = "note"

    public var id: String
    public var projectId: String
    /// Nil for a top-level note. Always a note in the same project — enforced by `NoteStore`,
    /// since SQLite cannot express "same project" as a foreign key.
    public var parentId: String?
    public var title: String
    /// Markdown. Nil and empty mean the same thing to the reader; both are kept as written.
    public var body: String?
    /// Order among siblings.
    public var position: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        projectId: String,
        parentId: String? = nil,
        title: String,
        body: String? = nil,
        position: Int = 0,
        createdAt: Date = .storableNow,
        updatedAt: Date = .storableNow
    ) {
        self.id = id
        self.projectId = projectId
        self.parentId = parentId
        self.title = title
        self.body = body
        self.position = position
        self.createdAt = createdAt.truncatedToStorablePrecision
        self.updatedAt = updatedAt.truncatedToStorablePrecision
    }

    /// `HierarchyItem`. The protocol is spelled `parentID`; the column is `parent_id`.
    public var parentID: String? { parentId }

    /// What the outline shows for a note that has never been named.
    public var displayTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled" : title
    }

    public enum CodingKeys: String, CodingKey, ColumnExpression {
        case id
        case projectId = "project_id"
        case parentId = "parent_id"
        case title
        case body
        case position
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}
