import ASDCore
import Foundation
import GRDB
import Testing
@testable import ASDData

@Suite("AppSettingsStore")
struct AppSettingsStoreTests {

    private func makeStore() throws -> AppSettingsStore {
        AppSettingsStore(database: try AppDatabase.inMemory())
    }

    @Test("a value round-trips")
    func roundTrip() async throws {
        let store = try makeStore()

        try await store.set("kill", for: .onTabClose)

        #expect(try await store.string(for: .onTabClose) == "kill")
    }

    @Test("an unset key reads as nil")
    func unsetIsNil() async throws {
        #expect(try await makeStore().string(for: .onTabClose) == nil)
    }

    @Test("writing again replaces rather than duplicating")
    func writeReplaces() async throws {
        let store = try makeStore()

        try await store.set("ask", for: .onTabClose)
        try await store.set("background", for: .onTabClose)

        #expect(try await store.string(for: .onTabClose) == "background")
    }

    @Test("writing nil clears the setting")
    func nilClears() async throws {
        let store = try makeStore()
        try await store.set("ask", for: .onTabClose)

        try await store.set(nil, for: .onTabClose)

        #expect(try await store.string(for: .onTabClose) == nil)
    }

    @Test("codable values round-trip")
    func codableRoundTrip() async throws {
        let store = try makeStore()
        let key = SettingKey(rawValue: "test_codable")

        try await store.setValue([BoardColumn(id: "backlog", title: "Backlog")], for: key)

        #expect(try await store.value([BoardColumn].self, for: key)?.map(\.title) == ["Backlog"])
    }

    // Written by an older build, or edited by hand. Falling back beats refusing to start.
    @Test("an unreadable stored value reads as nil instead of throwing")
    func corruptValueReadsAsNil() async throws {
        let store = try makeStore()
        let key = SettingKey(rawValue: "test_codable")

        try await store.set("{ not json", for: key)

        #expect(try await store.value([BoardColumn].self, for: key) == nil)
    }
}

@Suite("Board columns")
struct BoardColumnStorageTests {

    @Test("a board with no stored columns uses the defaults")
    func defaultsWhenUnset() {
        #expect(Board(title: "Work").effectiveColumns == BoardColumn.defaults)
    }

    // An empty list would leave a board with nowhere to put a card — a state the UI has no
    // sensible rendering for, so it is treated the same as "not configured".
    @Test("an empty stored list falls back to the defaults")
    func defaultsWhenEmpty() {
        #expect(Board(title: "Work", columns: []).effectiveColumns == BoardColumn.defaults)
    }

    @Test("stored columns survive a database round-trip, in order")
    func roundTrip() async throws {
        let database = try AppDatabase.inMemory()
        let store = BoardStore(database: database)
        let board = try await store.create(title: "Work")
        let columns = [
            BoardColumn(id: "backlog", title: "Backlog"),
            BoardColumn(id: "shipping", title: "Shipping"),
        ]

        try await store.setColumns(columns, on: board.id)

        #expect(try await store.board(id: board.id)?.columns == columns)
    }

    @Test("storing nil restores the defaults")
    func nilRestoresDefaults() async throws {
        let database = try AppDatabase.inMemory()
        let store = BoardStore(database: database)
        let board = try await store.create(title: "Work")
        try await store.setColumns([BoardColumn(id: "x", title: "X")], on: board.id)

        try await store.setColumns(nil, on: board.id)

        let reloaded = try await store.board(id: board.id)
        #expect(reloaded?.columns == nil)
        #expect(reloaded?.effectiveColumns == BoardColumn.defaults)
    }

    @Test("two boards keep separate column sets")
    func columnsArePerBoard() async throws {
        let database = try AppDatabase.inMemory()
        let store = BoardStore(database: database)
        let first = try await store.create(title: "First")
        let second = try await store.create(title: "Second")

        try await store.setColumns([BoardColumn(id: "only", title: "Only")], on: first.id)

        #expect(try await store.board(id: second.id)?.columns == nil)
    }

    // Removing a column and moving its cards has to be one transaction: a failure between the
    // two halves would leave cards in a status the board no longer draws.
    @Test("removing a column moves its cards and drops it in one step")
    func removeColumnMovesCards() async throws {
        let database = try AppDatabase.inMemory()
        let boards = BoardStore(database: database)
        let tasks = TaskStore(database: database)
        let board = try await boards.create(title: "Work")
        let moved = try await tasks.create(title: "Moved", status: "doing", onBoard: board.id)

        try await boards.removeColumn("doing", movingTasksTo: "todo", on: board.id)

        #expect(try await tasks.task(id: moved.id)?.status == "todo")
        #expect(try await boards.board(id: board.id)?.columns?.map(\.id) == ["todo", "done"])
    }

    @Test("removing a column only touches cards on that board")
    func removeColumnIsScopedToBoard() async throws {
        let database = try AppDatabase.inMemory()
        let boards = BoardStore(database: database)
        let tasks = TaskStore(database: database)
        let board = try await boards.create(title: "Work")
        let other = try await boards.create(title: "Other")
        let elsewhere = try await tasks.create(title: "Elsewhere", status: "doing", onBoard: other.id)

        try await boards.removeColumn("doing", movingTasksTo: "todo", on: board.id)

        #expect(try await tasks.task(id: elsewhere.id)?.status == "doing")
    }
}

@Suite("BoardColumn")
struct BoardColumnTests {

    @Test(
        "a column id is derived from its title",
        arguments: [
            ("To Do", "to-do"),
            ("In  Progress!", "in-progress"),
            ("Done", "done"),
            ("Ready for QA", "ready-for-qa"),
            ("  spaced  ", "spaced"),
        ]
    )
    func makesIDs(title: String, expected: String) {
        #expect(BoardColumn.makeID(from: title) == expected)
    }

    @Test("a title with nothing usable still yields a unique id")
    func unusableTitleGetsUniqueID() {
        let id = BoardColumn.makeID(from: "!!!")

        #expect(!id.isEmpty)
        #expect(id != BoardColumn.makeID(from: "!!!"), "ids must not collide")
    }

    // A task whose status matches no column would be invisible on the board. This is routine for
    // mirrored boards, whose statuses come from Jira, and happens locally when a column is
    // deleted while tasks still sit in it.
    @Test("statuses without a column get one appended so no task disappears")
    func unknownStatusesGetColumns() {
        let columns = BoardColumn.defaults.includingColumns(
            forStatuses: ["todo", "In Review", nil, "In Review"]
        )

        #expect(columns.map(\.id) == ["todo", "doing", "done", "In Review"])
        #expect(columns.last?.title == "In Review")
    }

    @Test("known statuses add nothing")
    func knownStatusesChangeNothing() {
        #expect(
            BoardColumn.defaults.includingColumns(forStatuses: ["todo", "done"])
                == BoardColumn.defaults
        )
    }
}

@Suite("WorkspaceStore")
struct WorkspaceStoreTests {

    private func makeStore() throws -> (WorkspaceStore, AppDatabase) {
        let db = try AppDatabase.inMemory()
        return (WorkspaceStore(database: db), db)
    }

    @Test("a workspace round-trips with its settings intact")
    func roundTrip() async throws {
        let (store, _) = try makeStore()
        let workspace = Workspace(
            name: "API",
            repoPath: "/dev/api",
            useWorktree: true,
            defaultBranch: "develop",
            worktreeRoot: "/dev/worktrees",
            setupCommand: "npm install"
        )

        try await store.create(workspace)

        let reloaded = try await store.workspace(id: workspace.id)
        #expect(reloaded == workspace)
        #expect(reloaded?.setupCommand == "npm install")
    }

    @Test("workspaces are listed by name")
    func listedByName() async throws {
        let (store, _) = try makeStore()
        try await store.create(Workspace(name: "Zebra", repoPath: "/z"))
        try await store.create(Workspace(name: "Alpha", repoPath: "/a"))

        #expect(try await store.all().map(\.name) == ["Alpha", "Zebra"])
    }

    // A folder of notes is a legitimate workspace: no git, no branch, no worktree (spec §5).
    @Test("a non-git folder is a valid workspace")
    func nonGitWorkspace() async throws {
        let (store, _) = try makeStore()
        let notes = Workspace(name: "Notes", repoPath: "/dev/notes", isGit: false, useWorktree: false)

        try await store.create(notes)

        let reloaded = try await store.workspace(id: notes.id)
        #expect(reloaded?.isGit == false)
        #expect(reloaded?.useWorktree == false)
    }

    @Test("the resolver reference carries name and path")
    func referenceForResolver() async throws {
        let (store, _) = try makeStore()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await store.create(workspace)

        let reference = try await store.reference(id: workspace.id)

        #expect(reference == WorkspaceReference(id: workspace.id, name: "API", repoPath: "/dev/api"))
        #expect(try await store.reference(id: nil) == nil)
        #expect(try await store.reference(id: "ghost") == nil)
    }

    // Deleting a workspace must not strand the global default pointing at a row that is gone.
    @Test("deleting a workspace clears it as the global default")
    func deleteClearsGlobalDefault() async throws {
        let (store, database) = try makeStore()
        let settings = AppSettingsStore(database: database)
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await store.create(workspace)
        try await settings.setDefaultWorkspaceID(workspace.id)

        try await store.delete(id: workspace.id)

        #expect(try await settings.defaultWorkspaceID() == nil)
    }

    @Test("deleting one workspace leaves another one's default alone")
    func deleteLeavesOtherDefault() async throws {
        let (store, database) = try makeStore()
        let settings = AppSettingsStore(database: database)
        let kept = Workspace(name: "Kept", repoPath: "/dev/kept")
        let removed = Workspace(name: "Removed", repoPath: "/dev/removed")
        try await store.create(kept)
        try await store.create(removed)
        try await settings.setDefaultWorkspaceID(kept.id)

        try await store.delete(id: removed.id)

        #expect(try await settings.defaultWorkspaceID() == kept.id)
    }
}
