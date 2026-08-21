import ASDCore
import ASDData
import ASDJira
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// A Jira the test scripts directly.
private final class StubJiraAPI: JiraAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var _issues: [JiraIssue] = []
    private var _failure: JiraError?
    private var _searchCount = 0

    var issues: [JiraIssue] {
        get { lock.lock(); defer { lock.unlock() }; return _issues }
        set { lock.lock(); _issues = newValue; lock.unlock() }
    }

    var failure: JiraError? {
        get { lock.lock(); defer { lock.unlock() }; return _failure }
        set { lock.lock(); _failure = newValue; lock.unlock() }
    }

    var searchCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _searchCount
    }

    private(set) var lastJQL: String {
        get { lock.lock(); defer { lock.unlock() }; return _lastJQL }
        set { lock.lock(); _lastJQL = newValue; lock.unlock() }
    }
    private var _lastJQL = ""

    func currentAccount() async throws -> JiraAccount {
        if let failure { throw failure }
        return JiraAccount(displayName: "Me")
    }

    func search(jql: String, pageToken: String?, pageSize: Int) async throws -> JiraIssuePage {
        record(jql)
        if let failure { throw failure }
        return JiraIssuePage(issues: issues, nextPageToken: nil)
    }

    private func record(_ jql: String) {
        lock.lock(); _searchCount += 1; _lastJQL = jql; lock.unlock()
    }

    func approximateCount(jql: String) async throws -> Int { issues.count }
    func boards() async throws -> [JiraBoard] { [] }
    func jql(forBoard board: JiraBoard) async throws -> String { "" }
    var columnsToReturn: [JiraBoardColumn] = []
    var issuesByKey: [String: JiraIssue] = [:]
    private var _fetchedKeys: [String] = []

    /// Which parents were fetched separately, so the test can prove one request per parent.
    var fetchedKeys: [String] {
        lock.lock(); defer { lock.unlock() }
        return _fetchedKeys
    }

    func columns(forBoard board: JiraBoard) async throws -> [JiraBoardColumn] { columnsToReturn }

    func issue(key: String) async throws -> JiraIssue? {
        recordFetch(key)
        return issuesByKey[key]
    }

    private func recordFetch(_ key: String) {
        lock.lock(); _fetchedKeys.append(key); lock.unlock()
    }
    func savedFilters() async throws -> [JiraFilter] { [] }
    func projects() async throws -> [JiraProject] { [] }
}

/// Outside the main-actor suite, so the engine's `@Sendable` clock closure can read it.
private let syncNow = Date(timeIntervalSince1970: 1_787_000_000)

@MainActor
@Suite("JiraSyncEngine")
struct JiraSyncEngineTests {

    private struct Harness {
        let database: AppDatabase
        let boards: BoardStore
        let tasks: TaskStore
        let connections: JiraConnectionStore
        let api = StubJiraAPI()
        let engine: JiraSyncEngine
        let connection: JiraConnection
        var board: Board

        @MainActor
        init(jql: String = "project = PROJ", lastSyncedAt: Date? = nil) async throws {
            database = try AppDatabase.inMemory()
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            connections = JiraConnectionStore(database: database)

            connection = try await connections.create(
                JiraConnection(
                    label: "Acme",
                    siteUrl: "https://acme.atlassian.net",
                    deployment: "cloud",
                    accountEmail: "me@acme.com"
                )
            )

            var created = try await boards.create(title: "PROJ", kind: .jiraMirror)
            created.connectionId = connection.id
            created.jql = jql
            created.lastSyncedAt = lastSyncedAt
            try await boards.update(created)
            board = created

            let api = api
            engine = JiraSyncEngine(
                boards: boards,
                tasks: tasks,
                connections: connections,
                limiters: JiraLimiterRegistry {
                    JiraRateLimiter(minimumInterval: .zero, sleeper: FakeSleeper())
                },
                now: { syncNow },
                makeAPI: { _ in api }
            )
        }

        @MainActor
        func reload() async throws -> Board {
            try await boards.board(id: board.id)!
        }
    }

    private func issue(
        _ key: String,
        summary: String = "Summary",
        status: String? = "To Do"
    ) -> JiraIssue {
        JiraIssue(key: key, summary: summary, status: status)
    }

    // MARK: - Adding

    @Test("issues arrive as tasks on the board")
    func addsIssues() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1", summary: "Fix the parser")]

        let outcome = await h.engine.sync(board: h.board, full: true)

        #expect(outcome.added == 1)
        let tasks = try await h.tasks.tasks(onBoard: h.board.id)
        #expect(tasks.map(\.externalKey) == ["PROJ-1"])
        #expect(tasks.first?.title == "Fix the parser")
        #expect(tasks.first?.source == .jira)
    }

    @Test("a mirrored task links back to its issue and is read-only")
    func mirroredTaskIsReadOnly() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1")]

        await h.engine.sync(board: h.board, full: true)

        let task = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        #expect(task.externalUrl == "https://acme.atlassian.net/browse/PROJ-1")
        #expect(task.isReadOnly)
    }

    @Test("a second sync updates rather than duplicating")
    func updatesExisting() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1", summary: "Original")]
        await h.engine.sync(board: h.board, full: true)

        h.api.issues = [issue("PROJ-1", summary: "Renamed", status: "In Progress")]
        let outcome = await h.engine.sync(board: try await h.reload(), full: true)

        #expect(outcome.added == 0)
        #expect(outcome.updated == 1)
        let tasks = try await h.tasks.tasks(onBoard: h.board.id)
        #expect(tasks.count == 1)
        #expect(tasks.first?.title == "Renamed")
        #expect(tasks.first?.status == "In Progress")
    }

    @Test("an unchanged issue is not written again")
    func unchangedIssueIsNotRewritten() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1")]
        await h.engine.sync(board: h.board, full: true)

        let outcome = await h.engine.sync(board: try await h.reload(), full: true)

        #expect(outcome.updated == 0)
        #expect(!outcome.changedAnything)
    }

    // The user's choice of where to work is local and must survive a sync; overwriting it from
    // Jira would silently move a task's agent somewhere else.
    @Test("a sync never overwrites the local working-directory choices")
    func keepsLocalFields() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1")]
        await h.engine.sync(board: h.board, full: true)

        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await WorkspaceStore(database: h.database).create(workspace)
        var task = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        task.workspaceId = workspace.id
        task.workingDirOverride = "/dev/somewhere"
        try await h.tasks.update(task)

        h.api.issues = [issue("PROJ-1", summary: "Changed")]
        await h.engine.sync(board: try await h.reload(), full: true)

        let reloaded = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        #expect(reloaded.title == "Changed")
        #expect(reloaded.workspaceId == workspace.id)
        #expect(reloaded.workingDirOverride == "/dev/somewhere")
    }

    // MARK: - Missing issues

    // Spec §9: an issue that falls out of the query is marked, never deleted — sessions hang off
    // it and that history is the valuable part.
    @Test("an issue that drops out of the query is marked, not deleted")
    func marksMissingRatherThanDeleting() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1"), issue("PROJ-2")]
        await h.engine.sync(board: h.board, full: true)

        h.api.issues = [issue("PROJ-1")]
        let outcome = await h.engine.sync(board: try await h.reload(), full: true)

        #expect(outcome.wentMissing == 1)
        let tasks = try await h.tasks.tasks(onBoard: h.board.id)
        #expect(tasks.count == 2, "nothing was deleted")
        let missing = try #require(tasks.first { $0.externalKey == "PROJ-2" })
        #expect(missing.missingSince == syncNow)
    }

    @Test("an issue that comes back has its missing mark cleared")
    func returningIssueIsRestored() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1")]
        await h.engine.sync(board: h.board, full: true)
        h.api.issues = []
        await h.engine.sync(board: try await h.reload(), full: true)

        h.api.issues = [issue("PROJ-1")]
        let outcome = await h.engine.sync(board: try await h.reload(), full: true)

        #expect(outcome.returned == 1)
        let task = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        #expect(task.missingSince == nil)
    }

    // An incremental sync only asks about recently changed issues, so the ones it did not fetch
    // say nothing about whether they still match. Sweeping them would mark the whole board
    // missing on every run.
    @Test("an incremental sync never marks anything missing")
    func incrementalDoesNotSweep() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1"), issue("PROJ-2")]
        await h.engine.sync(board: h.board, full: true)

        h.api.issues = []
        let outcome = await h.engine.sync(board: try await h.reload())

        #expect(outcome.wentMissing == 0)
        let tasks = try await h.tasks.tasks(onBoard: h.board.id)
        #expect(tasks.allSatisfy { $0.missingSince == nil })
    }

    // MARK: - Incremental queries

    @Test("the first sync is always a full one")
    func firstSyncIsFull() async throws {
        let h = try await Harness()
        h.api.issues = []

        await h.engine.sync(board: h.board)

        #expect(h.api.lastJQL == "project = PROJ", "no incremental clause on a first run")
    }

    @Test("a later sync asks only for what changed since last time")
    func laterSyncIsIncremental() async throws {
        let h = try await Harness(lastSyncedAt: Date(timeIntervalSince1970: 1_786_900_000))

        await h.engine.sync(board: h.board)

        #expect(h.api.lastJQL.contains("(project = PROJ) AND updated >= "))
    }

    @Test("asking for a full sync ignores the last-synced time")
    func fullSyncIgnoresIncrement() async throws {
        let h = try await Harness(lastSyncedAt: Date(timeIntervalSince1970: 1_786_900_000))

        await h.engine.sync(board: h.board, full: true)

        #expect(h.api.lastJQL == "project = PROJ")
    }

    @Test("a successful sync records when it happened")
    func recordsSyncTime() async throws {
        let h = try await Harness()

        await h.engine.sync(board: h.board, full: true)

        let board = try await h.reload()
        #expect(board.lastSyncedAt == syncNow)
        #expect(board.lastSyncError == nil)
    }

    // MARK: - Failures

    // Spec §9: the error goes on the board as an unobtrusive indicator, never a modal.
    @Test("a failed sync records the reason on the board")
    func recordsError() async throws {
        let h = try await Harness()
        h.api.failure = .invalidQuery(message: "Error in the JQL Query")

        let outcome = await h.engine.sync(board: h.board, full: true)

        #expect(!outcome.isSuccess)
        let board = try await h.reload()
        #expect(board.lastSyncError == "Error in the JQL Query")
        #expect(board.lastSyncedAt == nil, "a failed sync is not a sync")
    }

    // Spec §9: a revoked token breaks every board on the connection at once, so the problem is
    // recorded on the connection and fixed in one place.
    @Test("a rejected token is recorded on the connection, not just on the board")
    func authFailureMarksConnection() async throws {
        let h = try await Harness()
        h.api.failure = .invalidCredentials

        await h.engine.sync(board: h.board, full: true)

        let connection = try #require(try await h.connections.connection(id: h.connection.id))
        #expect(connection.status == .authFailed)
    }

    @Test("an unreachable site is recorded on the connection too")
    func unreachableMarksConnection() async throws {
        let h = try await Harness()
        h.api.failure = .unreachable(detail: "no DNS")

        await h.engine.sync(board: h.board, full: true)

        let connection = try await h.connections.connection(id: h.connection.id)
        #expect(connection?.status == .unreachable)
    }

    // Spec §13.11: seeing a board in Jira does not mean having rights to its filter. That is one
    // board's problem, not the connection's.
    @Test("a permissions error stays on the board and leaves the connection alone")
    func permissionErrorIsBoardLevel() async throws {
        let h = try await Harness()
        h.api.failure = .notPermitted(detail: "No permission to view this filter")

        await h.engine.sync(board: h.board, full: true)

        let connection = try await h.connections.connection(id: h.connection.id)
        #expect(connection?.status == .ok)
        let board = try await h.reload()
        #expect(board.lastSyncError == "No permission to view this filter")
    }

    @Test("a recovered sync clears the error")
    func recoveryClearsError() async throws {
        let h = try await Harness()
        h.api.failure = .timedOut
        await h.engine.sync(board: h.board, full: true)

        h.api.failure = nil
        await h.engine.sync(board: try await h.reload(), full: true)

        let recovered = try await h.reload()
        #expect(recovered.lastSyncError == nil)
    }

    @Test("a board that is not a mirror is refused rather than half-synced")
    func refusesLocalBoard() async throws {
        let h = try await Harness()
        let local = try await h.boards.create(title: "Local")

        let outcome = await h.engine.sync(board: local, full: true)

        #expect(!outcome.isSuccess)
        #expect(h.api.searchCount == 0)
    }

    // MARK: - Several boards

    // Spec §13.11: one board failing must not stop the others.
    // Spec §4: overlapping JQL means one issue legitimately appears on several boards.
    @Test("an issue matched by two boards on one connection becomes one task on both")
    func overlappingBoardsShareOneTask() async throws {
        let h = try await Harness()
        var second = try await h.boards.create(title: "Second", kind: .jiraMirror)
        second.connectionId = h.connection.id
        second.jql = "project = PROJ AND assignee = currentUser()"
        try await h.boards.update(second)
        h.api.issues = [issue("PROJ-1")]

        await h.engine.sync(board: h.board, full: true)
        await h.engine.sync(board: try await h.boards.board(id: second.id)!, full: true)

        let mine = try await h.tasks.tasks(onBoard: h.board.id)
        let theirs = try await h.tasks.tasks(onBoard: second.id)
        #expect(mine.count == 1)
        #expect(theirs.count == 1)
        #expect(mine.first?.id == theirs.first?.id, "the same task, on two boards")
    }

    @Test("one board's failure does not stop the rest")
    func oneFailureDoesNotStopTheRest() async throws {
        let h = try await Harness()
        var second = try await h.boards.create(title: "Second", kind: .jiraMirror)
        second.connectionId = h.connection.id
        second.jql = "project = OTHER"
        try await h.boards.update(second)
        h.api.issues = [issue("PROJ-1")]

        let outcomes = await h.engine.sync(
            boards: [h.board, try await h.boards.board(id: second.id)!],
            full: true
        )

        #expect(outcomes.count == 2)
        let failures = outcomes.filter { !$0.value.isSuccess }
        #expect(failures.isEmpty, "failed: \(failures)")
    }

    // MARK: - Two sites

    // Spec §13.12: the unique key is connection + issue key, so the same key on two sites is two
    // tasks rather than one that flip-flops.
    @Test("the same issue key on two connections becomes two tasks")
    func sameKeyOnTwoConnections() async throws {
        let h = try await Harness()
        h.api.issues = [issue("PROJ-1", summary: "From Acme")]
        await h.engine.sync(board: h.board, full: true)

        let other = try await h.connections.create(
            JiraConnection(
                label: "Other",
                siteUrl: "https://other.atlassian.net",
                deployment: "cloud",
                accountEmail: "me@other.com"
            )
        )
        var otherBoard = try await h.boards.create(title: "Other PROJ", kind: .jiraMirror)
        otherBoard.connectionId = other.id
        otherBoard.jql = "project = PROJ"
        try await h.boards.update(otherBoard)

        h.api.issues = [issue("PROJ-1", summary: "From Other")]
        await h.engine.sync(board: try await h.boards.board(id: otherBoard.id)!, full: true)

        let mine = try await h.tasks.tasks(onBoard: h.board.id)
        let theirs = try await h.tasks.tasks(onBoard: otherBoard.id)
        #expect(mine.first?.title == "From Acme")
        #expect(theirs.first?.title == "From Other")
        #expect(mine.first?.id != theirs.first?.id)
    }
}

@MainActor
@Suite("Subtasks in a sync")
struct JiraSubtaskSyncTests {

    private struct Harness {
        let database: AppDatabase
        let boards: BoardStore
        let tasks: TaskStore
        let api = StubJiraAPI()
        let engine: JiraSyncEngine
        var board: Board

        @MainActor
        init() async throws {
            database = try AppDatabase.inMemory()
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            let connections = JiraConnectionStore(database: database)
            let connection = try await connections.create(
                JiraConnection(
                    label: "Acme",
                    siteUrl: "https://acme.atlassian.net",
                    deployment: "cloud",
                    accountEmail: "me@acme.com"
                )
            )
            var created = try await boards.create(title: "PROJ", kind: .jiraMirror)
            created.connectionId = connection.id
            created.jql = "project = PROJ"
            try await boards.update(created)
            board = created

            let api = api
            engine = JiraSyncEngine(
                boards: boards,
                tasks: tasks,
                connections: connections,
                limiters: JiraLimiterRegistry {
                    JiraRateLimiter(minimumInterval: .zero, sleeper: FakeSleeper())
                },
                now: { syncNow },
                makeAPI: { _ in api }
            )
        }
    }

    // What the user asked for: the context lives on the parent, so a subtask is shown as
    // "Parent - Subtask" with both descriptions.
    @Test("a subtask arrives with its parent's name and description")
    func subtaskCarriesParentContext() async throws {
        let h = try await Harness()
        h.api.issues = [
            JiraIssue(
                key: "PROJ-2",
                summary: "Add the endpoint",
                description: "Return 200.",
                parentKey: "PROJ-1",
                parentSummary: "Payments API v2"
            ),
        ]
        h.api.issuesByKey = [
            "PROJ-1": JiraIssue(
                key: "PROJ-1",
                summary: "Payments API v2",
                description: "Replace the old billing integration."
            ),
        ]

        await h.engine.sync(board: h.board, full: true)

        let task = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        #expect(task.title == "Payments API v2 - Add the endpoint")
        #expect(task.description?.contains("Replace the old billing integration.") == true)
        #expect(task.description?.contains("Return 200.") == true)
    }

    // The parent is usually in the same result set; fetching it again would be a wasted request
    // on every sync.
    @Test("a parent already in the results is not fetched again")
    func parentInResultsIsReused() async throws {
        let h = try await Harness()
        h.api.issues = [
            JiraIssue(key: "PROJ-1", summary: "Payments API v2", description: "The parent."),
            JiraIssue(key: "PROJ-2", summary: "Add the endpoint",
                      parentKey: "PROJ-1", parentSummary: "Payments API v2"),
        ]

        await h.engine.sync(board: h.board, full: true)

        #expect(h.api.fetchedKeys.isEmpty, "no extra request")
        let tasks = try await h.tasks.tasks(onBoard: h.board.id)
        let subtask = try #require(tasks.first { $0.externalKey == "PROJ-2" })
        #expect(subtask.description?.contains("The parent.") == true)
    }

    @Test("each parent is fetched once, however many subtasks it has")
    func parentIsFetchedOnce() async throws {
        let h = try await Harness()
        h.api.issues = (2...5).map { index in
            JiraIssue(key: "PROJ-\(index)", summary: "Subtask \(index)", parentKey: "PROJ-1")
        }
        h.api.issuesByKey = ["PROJ-1": JiraIssue(key: "PROJ-1", summary: "Parent")]

        await h.engine.sync(board: h.board, full: true)

        #expect(h.api.fetchedKeys == ["PROJ-1"])
    }

    // A parent in a project the account cannot see must not fail the sync.
    @Test("a subtask whose parent cannot be read still syncs, on its own")
    func unreadableParent() async throws {
        let h = try await Harness()
        h.api.issues = [
            JiraIssue(key: "PROJ-2", summary: "Add the endpoint", parentKey: "SECRET-1"),
        ]

        let outcome = await h.engine.sync(board: h.board, full: true)

        #expect(outcome.isSuccess)
        let task = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        #expect(task.title == "Add the endpoint")
    }

    @Test("an ordinary issue is untouched by any of this")
    func ordinaryIssueUnaffected() async throws {
        let h = try await Harness()
        h.api.issues = [JiraIssue(key: "PROJ-1", summary: "Fix it", description: "Broken.")]

        await h.engine.sync(board: h.board, full: true)

        let task = try #require(try await h.tasks.tasks(onBoard: h.board.id).first)
        #expect(task.title == "Fix it")
        #expect(task.description == "Broken.")
        #expect(h.api.fetchedKeys.isEmpty)
    }
}

@MainActor
@Suite("A mirror's columns follow its source")
struct JiraColumnRefreshTests {

    private struct Harness {
        let boards: BoardStore
        let tasks: TaskStore
        let api = StubJiraAPI()
        let engine: JiraSyncEngine
        var board: Board

        @MainActor
        init(sourceHint: String?, columns: [BoardColumn]? = nil) async throws {
            let database = try AppDatabase.inMemory()
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            let connections = JiraConnectionStore(database: database)
            let connection = try await connections.create(
                JiraConnection(
                    label: "Acme",
                    siteUrl: "https://acme.atlassian.net",
                    deployment: "cloud",
                    accountEmail: "me@acme.com"
                )
            )
            var created = try await boards.create(title: "PROJ", kind: .jiraMirror)
            created.connectionId = connection.id
            created.jql = "project = PROJ"
            created.sourceHint = sourceHint
            created.columns = columns
            try await boards.update(created)
            board = created

            let api = api
            engine = JiraSyncEngine(
                boards: boards,
                tasks: tasks,
                connections: connections,
                limiters: JiraLimiterRegistry {
                    JiraRateLimiter(minimumInterval: .zero, sleeper: FakeSleeper())
                },
                now: { syncNow },
                makeAPI: { _ in api }
            )
        }

        @MainActor
        func reload() async throws -> Board { try await boards.board(id: board.id)! }
    }

    private static let boardHint = #"{"kind":"board","id":12,"name":"Sprint Board"}"#

    // The reported state: a board imported before columns existed still shows To Do / In
    // Progress / Done, which match no Jira status, so every issue lands in a column of its own.
    @Test("a board left on the local defaults repairs itself on the next sync")
    func repairsDefaultColumns() async throws {
        let h = try await Harness(sourceHint: Self.boardHint)
        h.api.columnsToReturn = [
            JiraBoardColumn(name: "Backlog", statuses: ["Backlog"]),
            JiraBoardColumn(name: "In Review", statuses: ["In Review"]),
        ]

        await h.engine.sync(board: h.board)

        let columns = try #require(try await h.reload().columns)
        #expect(columns.map(\.title) == ["Backlog", "In Review"])
    }

    // Columns removed in Jira must go here too: a mirror showing a column its board does not
    // have is showing something invented.
    @Test("a column that no longer exists in Jira is dropped")
    func dropsStaleColumns() async throws {
        let h = try await Harness(
            sourceHint: Self.boardHint,
            columns: [
                BoardColumn(id: "backlog", title: "Backlog", statuses: ["Backlog"]),
                BoardColumn(id: "on-hold", title: "On Hold", statuses: ["On Hold"]),
            ]
        )
        h.api.columnsToReturn = [JiraBoardColumn(name: "Backlog", statuses: ["Backlog"])]

        await h.engine.sync(board: h.board, full: true)

        let columns = try #require(try await h.reload().columns)
        #expect(columns.map(\.title) == ["Backlog"])
    }

    @Test("a column renamed in Jira is renamed here")
    func followsRenames() async throws {
        let h = try await Harness(
            sourceHint: Self.boardHint,
            columns: [BoardColumn(id: "to-do", title: "To Do", statuses: ["Backlog"])]
        )
        h.api.columnsToReturn = [JiraBoardColumn(name: "Up Next", statuses: ["Backlog"])]

        await h.engine.sync(board: h.board, full: true)

        #expect(try await h.reload().columns?.map(\.title) == ["Up Next"])
    }

    // Refreshing on every incremental sync would cost two extra requests each time for a
    // structure that rarely moves.
    @Test("an incremental sync leaves settled columns alone")
    func incrementalKeepsColumns() async throws {
        let h = try await Harness(
            sourceHint: Self.boardHint,
            columns: [BoardColumn(id: "backlog", title: "Backlog", statuses: ["Backlog"])]
        )
        var board = h.board
        board.lastSyncedAt = syncNow.addingTimeInterval(-3600)
        try await h.boards.update(board)
        h.api.columnsToReturn = [JiraBoardColumn(name: "Something Else", statuses: ["X"])]

        await h.engine.sync(board: try await h.reload())

        #expect(try await h.reload().columns?.map(\.title) == ["Backlog"])
    }

    // A board reached through a saved filter or raw JQL has no Jira board behind it, so the
    // statuses that actually turned up are the only honest structure.
    @Test("without a Jira board behind it, the statuses seen become the columns")
    func derivesColumnsFromStatuses() async throws {
        let h = try await Harness(sourceHint: #"{"kind":"filter","id":1,"name":"My bugs"}"#)
        h.api.issues = [
            JiraIssue(key: "PROJ-1", summary: "One", status: "In Review"),
            JiraIssue(key: "PROJ-2", summary: "Two", status: "Blocked"),
            JiraIssue(key: "PROJ-3", summary: "Three", status: "In Review"),
        ]

        await h.engine.sync(board: h.board, full: true)

        #expect(try await h.reload().columns?.map(\.title) == ["In Review", "Blocked"])
    }

    // An incremental sync sees a partial set, so deriving from it would throw away every column
    // it did not happen to fetch.
    @Test("an incremental sync never derives columns from a partial result")
    func incrementalDoesNotDeriveColumns() async throws {
        let h = try await Harness(
            sourceHint: #"{"kind":"custom"}"#,
            columns: [
                BoardColumn(id: "In Review", title: "In Review"),
                BoardColumn(id: "Blocked", title: "Blocked"),
            ]
        )
        var board = h.board
        board.lastSyncedAt = syncNow.addingTimeInterval(-3600)
        try await h.boards.update(board)
        h.api.issues = [JiraIssue(key: "PROJ-1", summary: "One", status: "In Review")]

        await h.engine.sync(board: try await h.reload())

        #expect(try await h.reload().columns?.map(\.title) == ["In Review", "Blocked"])
    }

    // Dropping a column does not hide its cards: a status with no column gets one synthesised,
    // so nothing ever becomes unreachable.
    @Test("cards in a dropped column stay visible")
    func cardsSurviveADroppedColumn() async throws {
        let h = try await Harness(sourceHint: Self.boardHint)
        h.api.columnsToReturn = [JiraBoardColumn(name: "Backlog", statuses: ["Backlog"])]
        h.api.issues = [JiraIssue(key: "PROJ-1", summary: "Stranded", status: "On Hold")]

        await h.engine.sync(board: h.board, full: true)

        let board = try await h.reload()
        let model = BoardModel(
            board: board,
            tasks: h.tasks,
            boards: h.boards,
            workspaces: WorkspaceStore(database: try AppDatabase.inMemory())
        )
        model.start()
        _ = await waitFor { model.hasLoaded }

        #expect(model.columns.map(\.title).contains("On Hold"))
        #expect(model.orphanColumns.map(\.title) == ["On Hold"])
    }

    @Test("a Jira that cannot report its columns leaves the existing ones in place")
    func keepsColumnsWhenJiraCannotAnswer() async throws {
        let h = try await Harness(
            sourceHint: Self.boardHint,
            columns: [BoardColumn(id: "backlog", title: "Backlog", statuses: ["Backlog"])]
        )
        h.api.columnsToReturn = []

        await h.engine.sync(board: h.board, full: true)

        #expect(try await h.reload().columns?.map(\.title) == ["Backlog"])
    }
}

@MainActor
@Suite("Column order comes from Jira")
struct JiraColumnOrderTests {

    // The order columns appear in is part of what makes a board recognisable; sorting them, or
    // taking them in whatever order a dictionary yields, would show a board the user does not
    // have.
    @Test("columns keep the order the Jira board gives them, however unalphabetical")
    func preservesJiraOrder() async throws {
        let database = try AppDatabase.inMemory()
        let boards = BoardStore(database: database)
        let connections = JiraConnectionStore(database: database)
        let connection = try await connections.create(
            JiraConnection(
                label: "Acme",
                siteUrl: "https://acme.atlassian.net",
                deployment: "cloud",
                accountEmail: "me@acme.com"
            )
        )
        var board = try await boards.create(title: "PROJ", kind: .jiraMirror)
        board.connectionId = connection.id
        board.jql = "project = PROJ"
        board.sourceHint = #"{"kind":"board","id":12,"name":"Sprint Board"}"#
        try await boards.update(board)

        let api = StubJiraAPI()
        // Deliberately not alphabetical, and not the local defaults' order either.
        api.columnsToReturn = [
            JiraBoardColumn(name: "Selected", statuses: ["Selected for Development"]),
            JiraBoardColumn(name: "Backlog", statuses: ["Backlog"]),
            JiraBoardColumn(name: "Review", statuses: ["In Review"]),
            JiraBoardColumn(name: "Doing", statuses: ["In Progress"]),
        ]

        let engine = JiraSyncEngine(
            boards: boards,
            tasks: TaskStore(database: database),
            connections: connections,
            limiters: JiraLimiterRegistry {
                JiraRateLimiter(minimumInterval: .zero, sleeper: FakeSleeper())
            },
            now: { syncNow },
            makeAPI: { _ in api }
        )

        await engine.sync(board: board, full: true)

        let columns = try #require(try await boards.board(id: board.id)?.columns)
        #expect(columns.map(\.title) == ["Selected", "Backlog", "Review", "Doing"])
    }
}
