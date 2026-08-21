import Foundation

/// A column on a local board.
///
/// `id` is what gets written to `task.status`, so it is stable and never shown; `title` is the
/// label and can be renamed freely without moving any task.
public struct BoardColumn: Codable, Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    /// What a new install starts with.
    public static let defaults: [BoardColumn] = [
        BoardColumn(id: "todo", title: "To Do"),
        BoardColumn(id: "doing", title: "In Progress"),
        BoardColumn(id: "done", title: "Done"),
    ]

    /// An id for `title` that no column in `existing` already uses. Two columns sharing an id
    /// would silently show each other's cards.
    public static func uniqueID(for title: String, among existing: [BoardColumn]) -> String {
        let base = makeID(from: title)
        let taken = Set(existing.map(\.id))
        guard taken.contains(base) else { return base }

        var suffix = 2
        while taken.contains("\(base)-\(suffix)") { suffix += 1 }
        return "\(base)-\(suffix)"
    }

    /// Turns a title into a usable column id: lowercased, spaces to dashes, nothing exotic.
    public static func makeID(from title: String) -> String {
        let slug = title.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { result, character in
                // Collapse runs of separators so "In  Progress!" does not become "in--progress-".
                if character == "-", result.hasSuffix("-") || result.isEmpty { return }
                result.append(character)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? UUID().uuidString : slug
    }
}

extension Array where Element == BoardColumn {
    /// Tasks whose status matches no column would otherwise be invisible. Mirrored boards get
    /// their columns from Jira's raw statuses, so this happens routinely there — and on local
    /// boards it happens whenever a column is deleted while tasks still sit in it.
    public func includingColumns(forStatuses statuses: [String?]) -> [BoardColumn] {
        var result = self
        var known = Set(map(\.id))
        for status in statuses.compactMap({ $0 }) where !known.contains(status) {
            known.insert(status)
            result.append(BoardColumn(id: status, title: status))
        }
        return result
    }
}
