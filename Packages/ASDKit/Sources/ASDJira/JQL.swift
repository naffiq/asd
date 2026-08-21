import Foundation

/// Builds and adjusts JQL.
public enum JQL {
    /// Adds `AND updated >= "..."` for an incremental sync.
    ///
    /// Inserted *before* any `ORDER BY`, which is the whole reason this is a function rather than
    /// string concatenation: appending to the end produces `... ORDER BY created AND updated >=
    /// ...`, which Jira rejects — and only ever on boards whose JQL happens to be sorted, so it
    /// looks intermittent.
    public static func addingIncrementalClause(
        to jql: String,
        since: Date,
        formatter: DateFormatter = incrementalDateFormatter
    ) -> String {
        let clause = "updated >= \"\(formatter.string(from: since))\""
        let trimmed = jql.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else { return clause }

        guard let orderByRange = rangeOfOrderBy(in: trimmed) else {
            return "(\(trimmed)) AND \(clause)"
        }

        let condition = trimmed[trimmed.startIndex..<orderByRange.lowerBound]
            .trimmingCharacters(in: .whitespaces)
        let ordering = trimmed[orderByRange.lowerBound...]

        guard !condition.isEmpty else { return "\(clause) \(ordering)" }
        return "(\(condition)) AND \(clause) \(ordering)"
    }

    /// Finds a top-level `ORDER BY`, ignoring one inside a quoted string.
    static func rangeOfOrderBy(in jql: String) -> Range<String.Index>? {
        var insideQuotes = false
        var quoteCharacter: Character?
        var index = jql.startIndex

        while index < jql.endIndex {
            let character = jql[index]

            if insideQuotes {
                if character == quoteCharacter { insideQuotes = false }
                index = jql.index(after: index)
                continue
            }
            if character == "\"" || character == "'" {
                insideQuotes = true
                quoteCharacter = character
                index = jql.index(after: index)
                continue
            }

            if character.lowercased() == "o",
               let range = matchOrderBy(in: jql, at: index) {
                return range
            }
            index = jql.index(after: index)
        }
        return nil
    }

    private static func matchOrderBy(in jql: String, at index: String.Index) -> Range<String.Index>? {
        let remainder = jql[index...]
        guard remainder.count >= 8 else { return nil }
        let candidate = remainder.prefix(8)
        guard candidate.lowercased() == "order by" else { return nil }

        // Must be a word boundary: `border by` is not an ordering clause.
        if index > jql.startIndex {
            let previous = jql[jql.index(before: index)]
            guard previous.isWhitespace || previous == ")" else { return nil }
        }
        return index..<jql.index(index, offsetBy: 8)
    }

    /// The format Jira's JQL accepts for a timestamp. Minute precision: Jira rejects seconds.
    public static let incrementalDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    // MARK: - Presets

    /// Spec §9 step 4: the quick presets, so most people never have to write JQL.
    public struct Presets: Sendable, Equatable {
        public var project: String?
        public var onlyMine: Bool
        public var onlyOpen: Bool
        public var updatedWithinDays: Int?

        public init(
            project: String? = nil,
            onlyMine: Bool = false,
            onlyOpen: Bool = false,
            updatedWithinDays: Int? = nil
        ) {
            self.project = project
            self.onlyMine = onlyMine
            self.onlyOpen = onlyOpen
            self.updatedWithinDays = updatedWithinDays
        }
    }

    public static func build(from presets: Presets) -> String {
        var clauses: [String] = []

        if let project = presets.project?.trimmingCharacters(in: .whitespaces), !project.isEmpty {
            clauses.append("project = \(quoted(project))")
        }
        if presets.onlyMine {
            clauses.append("assignee = currentUser()")
        }
        if presets.onlyOpen {
            clauses.append("statusCategory != Done")
        }
        if let days = presets.updatedWithinDays, days > 0 {
            clauses.append("updated >= -\(days)d")
        }

        guard !clauses.isEmpty else { return "ORDER BY updated DESC" }
        return clauses.joined(separator: " AND ") + " ORDER BY updated DESC"
    }

    /// Project keys are bare words; anything else has to be quoted.
    static func quoted(_ value: String) -> String {
        let isPlainKey = value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
        return isPlainKey ? value : "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }
}
