import ASDCore
import ASDData
import ASDJira
import Foundation

public struct SyncOutcome: Sendable, Equatable {
    public var added: Int
    public var updated: Int
    /// Tasks that dropped out of the query. Marked, never deleted (spec §9).
    public var wentMissing: Int
    /// Tasks that had gone missing and came back.
    public var returned: Int
    public var error: String?

    public init(
        added: Int = 0,
        updated: Int = 0,
        wentMissing: Int = 0,
        returned: Int = 0,
        error: String? = nil
    ) {
        self.added = added
        self.updated = updated
        self.wentMissing = wentMissing
        self.returned = returned
        self.error = error
    }

    public var isSuccess: Bool { error == nil }
    public var changedAnything: Bool { added + updated + wentMissing + returned > 0 }
}

/// Mirrors a Jira board into local tasks.
///
/// Read-only in every direction: nothing here ever writes to Jira (spec §9). The rules that are
/// easy to get wrong and expensive to get wrong live here — uniqueness per connection, and never
/// deleting a task that fell out of a query.
@MainActor
public final class JiraSyncEngine {
    private let boards: BoardStore
    private let tasks: TaskStore
    private let connections: JiraConnectionStore
    private let makeAPI: @MainActor (JiraConnection) throws -> any JiraAPI
    private let limiters: JiraLimiterRegistry
    private let now: @Sendable () -> Date

    public init(
        boards: BoardStore,
        tasks: TaskStore,
        connections: JiraConnectionStore,
        limiters: JiraLimiterRegistry,
        now: @escaping @Sendable () -> Date = { Date() },
        makeAPI: @escaping @MainActor (JiraConnection) throws -> any JiraAPI
    ) {
        self.boards = boards
        self.tasks = tasks
        self.connections = connections
        self.limiters = limiters
        self.now = now
        self.makeAPI = makeAPI
    }

    /// Syncs one board.
    ///
    /// `full` re-reads everything; otherwise only issues touched since the last sync are fetched
    /// and the missing-issue sweep is skipped — an incremental result says nothing about the
    /// issues it did not ask for.
    @discardableResult
    public func sync(board: Board, full: Bool = false) async -> SyncOutcome {
        guard board.kind == .jiraMirror, let connectionID = board.connectionId else {
            return SyncOutcome(error: "This board is not a Jira mirror.")
        }

        do {
            guard let connection = try await connections.connection(id: connectionID) else {
                return try await record(SyncOutcome(error: "Its Jira connection is gone."), on: board)
            }

            let api = try makeAPI(connection)
            let limiter = await limiters.limiter(for: connectionID)
            let isFull = full || board.lastSyncedAt == nil
            let jql = isFull
                ? (board.jql ?? "")
                : JQL.addingIncrementalClause(to: board.jql ?? "", since: board.lastSyncedAt!)

            var issues = try await fetchAll(jql: jql, api: api, limiter: limiter)
            issues = try await fillInParents(of: issues, api: api, limiter: limiter)
            let refreshed = try await refreshColumns(
                of: board, issues: issues, api: api, limiter: limiter, full: isFull
            )
            var outcome = try await apply(
                issues, board: refreshed, connection: connection, full: isFull
            )

            try await connections.recordStatus(.ok, for: connectionID)
            outcome.error = nil
            return try await record(outcome, on: refreshed, syncedAt: now())
        } catch let error as JiraError {
            // Spec §9: a revoked token breaks every board on the connection at once, so it is
            // recorded on the connection and fixed in one place — not repeated on each board.
            if error.isConnectionLevel {
                try? await connections.recordStatus(
                    error == .invalidCredentials ? .authFailed : .unreachable,
                    for: connectionID
                )
            }
            return (try? await record(
                SyncOutcome(error: error.errorDescription), on: board
            )) ?? SyncOutcome(error: error.errorDescription)
        } catch {
            return (try? await record(
                SyncOutcome(error: String(describing: error)), on: board
            )) ?? SyncOutcome(error: String(describing: error))
        }
    }

    /// Syncs several boards, one failure never stopping the rest.
    ///
    /// Spec §13.11: a user can see a board in Jira without having rights to its filter, so one
    /// board returning 403 must not take the others down with it.
    @discardableResult
    public func sync(boards boardsToSync: [Board], full: Bool = false) async -> [String: SyncOutcome] {
        var outcomes: [String: SyncOutcome] = [:]
        for board in boardsToSync {
            outcomes[board.id] = await sync(board: board, full: full)
        }
        return outcomes
    }

    // MARK: - Fetching

    private func fetchAll(
        jql: String,
        api: any JiraAPI,
        limiter: JiraRateLimiter
    ) async throws -> [JiraIssue] {
        var issues: [JiraIssue] = []
        var token: String?
        // A guard against a server that keeps handing out cursors: 200 pages of 50 is far more
        // than any personal board, and looping forever is worse than stopping early.
        var pages = 0

        repeat {
            let page = try await limiter.run { [token] in
                try await api.search(jql: jql, pageToken: token, pageSize: 50)
            }
            issues += page.issues
            token = page.nextPageToken
            pages += 1
        } while token != nil && pages < 200

        return issues
    }

    /// Fills in each subtask's parent description.
    ///
    /// The parent Jira inlines on a subtask carries only a summary, and the description is where
    /// the actual context lives — which is the whole reason a subtask is shown as
    /// "Parent - Subtask" here. Parents already in the results are reused; the rest are fetched
    /// once each, through the same limiter as everything else.
    private func fillInParents(
        of issues: [JiraIssue],
        api: any JiraAPI,
        limiter: JiraRateLimiter
    ) async throws -> [JiraIssue] {
        let parentKeys = Set(issues.compactMap(\.parentKey))
        guard !parentKeys.isEmpty else { return issues }

        var parents = Dictionary(
            issues.filter { parentKeys.contains($0.key) }.map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for key in parentKeys where parents[key] == nil {
            // A parent the account cannot see comes back nil; the subtask still syncs, just
            // without the extra context.
            if let parent = try? await limiter.run({ try await api.issue(key: key) }) {
                parents[key] = parent
            }
        }

        return issues.map { issue in
            guard let parentKey = issue.parentKey, let parent = parents[parentKey] else {
                return issue
            }
            var filled = issue
            filled.parentSummary = parent.summary
            filled.parentDescription = parent.description
            return filled
        }
    }

    /// Brings the board's columns back in line with its source.
    ///
    /// A mirror's structure has to come from Jira, not from the local defaults: a board left with
    /// To Do / In Progress / Done matches no Jira status at all, and every issue ends up in a
    /// column synthesised for it. Columns that no longer exist in the source are dropped — a
    /// mirror showing columns its Jira board does not have is showing something invented.
    private func refreshColumns(
        of board: Board,
        issues: [JiraIssue],
        api: any JiraAPI,
        limiter: JiraRateLimiter,
        full: Bool
    ) async throws -> Board {
        guard let columns = try await columns(
            for: board, issues: issues, api: api, limiter: limiter, full: full
        ), !columns.isEmpty, columns != board.columns else {
            return board
        }

        var updated = board
        updated.columns = columns
        try await boards.update(updated)
        return updated
    }

    private func columns(
        for board: Board,
        issues: [JiraIssue],
        api: any JiraAPI,
        limiter: JiraRateLimiter,
        full: Bool
    ) async throws -> [BoardColumn]? {
        if let jiraBoardID = board.importedJiraBoardID {
            // Refreshed on a full sync, and whenever the board has no columns yet — which is how
            // a board imported before columns existed repairs itself.
            guard full || board.columns == nil else { return nil }

            let jiraColumns = try? await limiter.run {
                try await api.columns(forBoard: JiraBoard(id: jiraBoardID, name: board.title))
            }
            return jiraColumns?.map {
                BoardColumn(
                    id: BoardColumn.makeID(from: $0.name),
                    title: $0.name,
                    statuses: $0.statuses
                )
            }
        }

        // No Jira board behind this one, so the statuses that actually turned up are the only
        // honest structure. Only on a full sync: an incremental one sees a partial set and would
        // throw away every column it did not happen to fetch.
        guard full else { return nil }
        var seen = Set<String>()
        return issues
            .compactMap(\.status)
            .filter { seen.insert($0).inserted }
            .map { BoardColumn(id: $0, title: $0) }
    }

    // MARK: - Applying

    private func apply(
        _ issues: [JiraIssue],
        board: Board,
        connection: JiraConnection,
        full: Bool
    ) async throws -> SyncOutcome {
        var outcome = SyncOutcome()
        let existing = try await tasks.tasks(onBoard: board.id)
        var byKey = Dictionary(
            existing.compactMap { task in task.externalKey.map { ($0, task) } },
            uniquingKeysWith: { first, _ in first }
        )

        for issue in issues {
            if var task = byKey.removeValue(forKey: issue.key) {
                let merged = Self.merge(issue, into: task, connection: connection)
                if merged != task {
                    // A task that had dropped out and come back is worth counting separately:
                    // it usually means someone changed the query, not the issue.
                    if task.missingSince != nil { outcome.returned += 1 } else { outcome.updated += 1 }
                    task = merged
                    try await tasks.update(task)
                }
            } else if let elsewhere = try await tasks.task(
                connectionID: connection.id,
                externalKey: issue.key
            ) {
                // Already mirrored by another board on this connection. Overlapping JQL is a
                // supported setup (spec §4), so this board links to the same task rather than
                // inserting a second one — which the unique index would reject anyway.
                try await tasks.addToBoard(taskID: elsewhere.id, boardID: board.id)
                let merged = Self.merge(issue, into: elsewhere, connection: connection)
                if merged != elsewhere { try await tasks.update(merged) }
                outcome.added += 1
            } else {
                try await insert(issue, board: board, connection: connection)
                outcome.added += 1
            }
        }

        // Spec §9: issues that fell out of the query are marked, never deleted — sessions hang
        // off them and that history is the valuable part. Only meaningful on a full sync: an
        // incremental one never asked about the issues it did not fetch.
        if full {
            for (_, task) in byKey where task.missingSince == nil {
                var missing = task
                missing.missingSince = now()
                try await tasks.update(missing)
                outcome.wentMissing += 1
            }
        }

        return outcome
    }

    private func insert(_ issue: JiraIssue, board: Board, connection: JiraConnection) async throws {
        // Spec §13.12: the unique key is connection + issue key, so PROJ-1 on two sites is two
        // tasks rather than one that flip-flops between them.
        let task = TaskItem(
            source: .jira,
            connectionId: connection.id,
            externalKey: issue.key,
            externalUrl: "\(connection.siteUrl)/browse/\(issue.key)",
            title: issue.composedSummary,
            description: issue.composedDescription,
            status: issue.status,
            assignee: issue.assignee,
            labels: Self.encodeLabels(issue.labels),
            raw: issue.raw,
            updatedAt: issue.updated,
            syncedAt: now()
        )
        try await tasks.create(task, onBoard: board.id)
    }

    /// Merges Jira's version into the stored task, leaving the fields the user owns alone.
    ///
    /// `workspaceId` and `workingDirOverride` are the user's local choices about *where* to work.
    /// Overwriting them from Jira would silently move a task's agent somewhere else.
    static func merge(
        _ issue: JiraIssue,
        into task: TaskItem,
        connection: JiraConnection
    ) -> TaskItem {
        var merged = task
        merged.title = issue.composedSummary
        merged.description = issue.composedDescription
        merged.status = issue.status
        merged.assignee = issue.assignee
        merged.labels = encodeLabels(issue.labels)
        merged.raw = issue.raw
        merged.updatedAt = issue.updated
        merged.externalUrl = "\(connection.siteUrl)/browse/\(issue.key)"
        merged.missingSince = nil
        return merged
    }

    static func encodeLabels(_ labels: [String]) -> String? {
        guard !labels.isEmpty else { return nil }
        return (try? JSONEncoder().encode(labels)).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: - Recording

    @discardableResult
    private func record(
        _ outcome: SyncOutcome,
        on board: Board,
        syncedAt: Date? = nil
    ) async throws -> SyncOutcome {
        var updated = board
        updated.lastSyncError = outcome.error
        if let syncedAt { updated.lastSyncedAt = syncedAt }
        try await boards.update(updated)
        return outcome
    }
}

/// One rate limiter per connection, shared by every board that uses it (spec §9).
public actor JiraLimiterRegistry {
    private var limiters: [String: JiraRateLimiter] = [:]
    private let make: @Sendable () -> JiraRateLimiter

    public init(make: @escaping @Sendable () -> JiraRateLimiter = { JiraRateLimiter() }) {
        self.make = make
    }

    public func limiter(for connectionID: String) -> JiraRateLimiter {
        if let existing = limiters[connectionID] { return existing }
        let limiter = make()
        limiters[connectionID] = limiter
        return limiter
    }
}
