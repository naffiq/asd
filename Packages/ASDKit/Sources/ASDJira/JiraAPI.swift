import ASDCore
import Foundation

/// Who the token belongs to (`/myself`).
public struct JiraAccount: Sendable, Equatable {
    public var accountID: String?
    public var displayName: String
    public var emailAddress: String?
    public var avatarURL: String?

    public init(
        accountID: String? = nil,
        displayName: String,
        emailAddress: String? = nil,
        avatarURL: String? = nil
    ) {
        self.accountID = accountID
        self.displayName = displayName
        self.emailAddress = emailAddress
        self.avatarURL = avatarURL
    }
}

/// One issue, reduced to what the tracker stores.
public struct JiraIssue: Sendable, Equatable {
    public var key: String
    public var summary: String
    public var description: String?
    public var status: String?
    public var assignee: String?
    public var labels: [String]
    public var updated: Date?
    /// The parent issue, when this is a subtask. Jira's inline parent carries a summary but
    /// never a description, so the description is filled in separately.
    public var parentKey: String?
    public var parentSummary: String?
    public var parentDescription: String?
    /// The whole `fields` object, kept for the prompt builder (spec §4).
    public var raw: String?

    public var isSubtask: Bool { parentKey != nil }

    public init(
        key: String,
        summary: String,
        description: String? = nil,
        status: String? = nil,
        assignee: String? = nil,
        labels: [String] = [],
        updated: Date? = nil,
        parentKey: String? = nil,
        parentSummary: String? = nil,
        parentDescription: String? = nil,
        raw: String? = nil
    ) {
        self.key = key
        self.summary = summary
        self.description = description
        self.status = status
        self.assignee = assignee
        self.labels = labels
        self.updated = updated
        self.parentKey = parentKey
        self.parentSummary = parentSummary
        self.parentDescription = parentDescription
        self.raw = raw
    }

    /// What the tracker shows for a subtask: the parent's context first, because that is where
    /// the meaning is, then the subtask's own name.
    public var composedSummary: String {
        guard let parentSummary, !parentSummary.isEmpty else { return summary }
        return "\(parentSummary) - \(summary)"
    }

    public var composedDescription: String? {
        let parent = parentDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
        let own = description?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch (parent?.isEmpty == false ? parent : nil, own?.isEmpty == false ? own : nil) {
        case let (parent?, own?): return "\(parent)\n\n---\n\n\(own)"
        case let (parent?, nil): return parent
        case let (nil, own?): return own
        case (nil, nil): return nil
        }
    }
}

public struct JiraIssuePage: Sendable, Equatable {
    public var issues: [JiraIssue]
    /// Cloud's cursor. Nil means this was the last page.
    public var nextPageToken: String?

    public init(issues: [JiraIssue], nextPageToken: String? = nil) {
        self.issues = issues
        self.nextPageToken = nextPageToken
    }

    public var isLastPage: Bool { nextPageToken == nil }
}

/// A board in Jira's own sense, offered for import (spec §9 step 4).
public struct JiraBoard: Sendable, Equatable, Identifiable {
    public var id: Int
    public var name: String
    public var type: String?
    public var projectKey: String?
    /// Filled in from the board's configuration, which is a second request.
    public var filterID: Int?

    public init(
        id: Int,
        name: String,
        type: String? = nil,
        projectKey: String? = nil,
        filterID: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.projectKey = projectKey
        self.filterID = filterID
    }
}

/// One column of a Jira board, with the statuses it groups.
public struct JiraBoardColumn: Sendable, Equatable {
    public var name: String
    /// Status *names*, resolved from the ids the board configuration gives.
    public var statuses: [String]

    public init(name: String, statuses: [String]) {
        self.name = name
        self.statuses = statuses
    }
}

public struct JiraFilter: Sendable, Equatable, Identifiable {
    public var id: Int
    public var name: String
    public var jql: String

    public init(id: Int, name: String, jql: String) {
        self.id = id
        self.name = name
        self.jql = jql
    }
}

public struct JiraProject: Sendable, Equatable, Identifiable {
    public var id: String
    public var key: String
    public var name: String

    public init(id: String, key: String, name: String) {
        self.id = id
        self.key = key
        self.name = name
    }
}

/// One interface over two dialects.
///
/// Spec §9: Cloud and Server/DC differ in their search API — cursor pagination against
/// `/rest/api/3/search/jql` versus `startAt` against `/rest/api/2/search` — and that difference
/// is hidden here rather than leaking into the sync engine.
public protocol JiraAPI: Sendable {
    /// Who the credentials belong to. Also the connection check (spec §9 step 3).
    func currentAccount() async throws -> JiraAccount

    /// One page of results.
    func search(
        jql: String,
        pageToken: String?,
        pageSize: Int
    ) async throws -> JiraIssuePage

    /// How many issues the query matches, for the preview.
    func approximateCount(jql: String) async throws -> Int

    /// Boards the account can see.
    func boards() async throws -> [JiraBoard]

    /// The JQL behind a board, via its filter.
    func jql(forBoard board: JiraBoard) async throws -> String

    /// The board's own columns, so a mirror looks like the board it mirrors.
    func columns(forBoard board: JiraBoard) async throws -> [JiraBoardColumn]

    /// One issue by key. Used to fetch a subtask's parent when the parent is not itself in the
    /// query's results.
    func issue(key: String) async throws -> JiraIssue?

    /// The account's saved filters.
    func savedFilters() async throws -> [JiraFilter]

    func projects() async throws -> [JiraProject]
}

/// The fields the tracker asks for.
///
/// Spec §9: never fetch the whole issue. Cloud's search endpoint now *requires* an explicit list
/// anyway, so this is not merely an optimisation.
public enum JiraFields {
    public static let wanted = [
        "summary", "description", "status", "assignee", "labels", "updated", "parent",
    ]
}
