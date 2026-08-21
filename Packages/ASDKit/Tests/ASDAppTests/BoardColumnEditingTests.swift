import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("Board column editing")
struct BoardColumnEditingTests {

    private struct Harness {
        let database: AppDatabase
        let boards: BoardStore
        let tasks: TaskStore
        let model: BoardModel

        @MainActor
        init(kind: Board.Kind = .local) async throws {
            database = try AppDatabase.inMemory()
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            let board = try await boards.create(title: "Work", kind: kind)
            model = BoardModel(
                board: board,
                tasks: tasks,
                boards: boards,
                workspaces: WorkspaceStore(database: database)
            )
            model.start()
            _ = await waitFor { model.hasLoaded }
        }

        @MainActor
        func addCard(_ title: String, to columnID: String) async throws {
            _ = try await tasks.create(title: title, status: columnID, onBoard: model.board.id)
        }

        @MainActor
        func storedColumns() async throws -> [BoardColumn]? {
            try await boards.board(id: model.board.id)?.columns
        }
    }

    private static func column(_ id: String) -> BoardColumn {
        BoardColumn(id: id, title: id)
    }

    // MARK: - Defaults

    @Test("a new board starts on the defaults, without writing them down")
    func startsOnDefaults() async throws {
        let h = try await Harness()

        #expect(h.model.configuredColumns == BoardColumn.defaults)
        #expect(try await h.storedColumns() == nil, "defaults are implied, not stored")
    }

    // MARK: - Adding

    @Test("a column can be added")
    func addColumn() async throws {
        let h = try await Harness()

        let added = await h.model.addColumn(title: "In Review")

        #expect(added?.id == "in-review")
        #expect(await waitFor { h.model.configuredColumns.map(\.title).last == "In Review" })
    }

    @Test("a blank column title adds nothing")
    func blankColumnTitleRejected() async throws {
        let h = try await Harness()

        #expect(await h.model.addColumn(title: "   ") == nil)
        #expect(h.model.configuredColumns.count == 3)
    }

    // Two columns sharing an id would silently show the same cards in both places.
    @Test("a duplicate column name still gets its own id")
    func duplicateNamesGetDistinctIDs() async throws {
        let h = try await Harness()

        let first = await h.model.addColumn(title: "Review")
        _ = await waitFor { h.model.configuredColumns.count == 4 }
        let second = await h.model.addColumn(title: "Review")

        #expect(first?.id == "review")
        #expect(second?.id == "review-2")
    }

    // MARK: - Renaming

    // The id is what `task.status` holds. Renaming must not touch it, or every card in the
    // column would be orphaned by a cosmetic edit.
    @Test("renaming a column leaves its cards exactly where they are")
    func renameKeepsCards() async throws {
        let h = try await Harness()
        try await h.addCard("Card", to: "todo")
        _ = await waitFor { h.model.count(in: Self.column("todo")) == 1 }

        await h.model.renameColumn(BoardColumn.defaults[0], to: "Inbox")

        #expect(await waitFor { h.model.configuredColumns.first?.title == "Inbox" })
        #expect(h.model.configuredColumns.first?.id == "todo")
        #expect(h.model.count(in: Self.column("todo")) == 1)
    }

    @Test("renaming to blank is ignored")
    func renameToBlankIgnored() async throws {
        let h = try await Harness()

        await h.model.renameColumn(BoardColumn.defaults[0], to: "  ")

        #expect(h.model.configuredColumns.first?.title == "To Do")
    }

    // MARK: - Reordering

    @Test("columns can be reordered, and the new order sticks")
    func reorderByOffsets() async throws {
        let h = try await Harness()

        // Move "Done" (index 2) to the front.
        await h.model.moveColumns(fromOffsets: IndexSet(integer: 2), toOffset: 0)

        #expect(await waitFor {
            h.model.configuredColumns.map(\.id) == ["done", "todo", "doing"]
        })
        #expect(try await h.storedColumns()?.map(\.id) == ["done", "todo", "doing"])
    }

    @Test("moving a column to the end works")
    func moveToEnd() async throws {
        let h = try await Harness()

        await h.model.moveColumns(fromOffsets: IndexSet(integer: 0), toOffset: 3)

        #expect(await waitFor {
            h.model.configuredColumns.map(\.id) == ["doing", "done", "todo"]
        })
    }

    @Test("several columns can be moved at once, keeping their relative order")
    func moveSeveral() async throws {
        let h = try await Harness()
        await h.model.addColumn(title: "Review")
        _ = await waitFor { h.model.configuredColumns.count == 4 }

        await h.model.moveColumns(fromOffsets: IndexSet([0, 1]), toOffset: 4)

        #expect(await waitFor {
            h.model.configuredColumns.map(\.id) == ["done", "review", "todo", "doing"]
        })
    }

    // Reordering is presentation only: a card's status is unrelated to where its column sits.
    @Test("reordering columns does not move a single card")
    func reorderKeepsCards() async throws {
        let h = try await Harness()
        try await h.addCard("T", to: "todo")
        try await h.addCard("D", to: "done")
        _ = await waitFor { h.model.tasks.count == 2 }

        await h.model.moveColumns(fromOffsets: IndexSet(integer: 2), toOffset: 0)

        #expect(await waitFor { h.model.configuredColumns.first?.id == "done" })
        #expect(h.model.tasks(in: Self.column("todo")).map(\.title) == ["T"])
        #expect(h.model.tasks(in: Self.column("done")).map(\.title) == ["D"])
    }

    @Test("reordering by id puts the columns in exactly that order")
    func reorderByIDs() async throws {
        let h = try await Harness()

        await h.model.reorderColumns(ids: ["done", "todo", "doing"])

        #expect(await waitFor {
            h.model.configuredColumns.map(\.id) == ["done", "todo", "doing"]
        })
    }

    // A drag racing another edit, or a stale list from the view.
    @Test("reordering ignores unknown ids and keeps the columns it was not told about")
    func reorderToleratesStaleInput() async throws {
        let h = try await Harness()

        await h.model.reorderColumns(ids: ["done", "deleted-column"])

        #expect(await waitFor {
            h.model.configuredColumns.map(\.id) == ["done", "todo", "doing"]
        })
    }

    // MARK: - Removing

    @Test("an empty column is removed outright")
    func removeEmptyColumn() async throws {
        let h = try await Harness()

        #expect(h.model.canRemoveColumn(BoardColumn.defaults[2]))
        await h.model.removeColumn(BoardColumn.defaults[2], movingTasksTo: nil)

        #expect(await waitFor { h.model.configuredColumns.map(\.id) == ["todo", "doing"] })
    }

    @Test("removing a column moves its cards where you said")
    func removeColumnMovesCards() async throws {
        let h = try await Harness()
        try await h.addCard("A", to: "doing")
        try await h.addCard("B", to: "doing")
        _ = await waitFor { h.model.count(in: Self.column("doing")) == 2 }

        await h.model.removeColumn(BoardColumn.defaults[1], movingTasksTo: BoardColumn.defaults[0])

        #expect(await waitFor { h.model.configuredColumns.map(\.id) == ["todo", "done"] })
        #expect(h.model.tasks(in: Self.column("todo")).map(\.title) == ["A", "B"])
    }

    // Dropping a column that still holds cards would leave them in a status nothing draws — and
    // the synthesised-column safety net would immediately bring the column back, making the
    // deletion look like it silently failed.
    @Test("removing a column with cards refuses until a destination is chosen")
    func removeColumnWithCardsRequiresDestination() async throws {
        let h = try await Harness()
        try await h.addCard("A", to: "doing")
        _ = await waitFor { h.model.count(in: Self.column("doing")) == 1 }

        await h.model.removeColumn(BoardColumn.defaults[1], movingTasksTo: nil)

        #expect(h.model.configuredColumns.count == 3, "nothing was removed")
        #expect(h.model.lastError?.contains("Choose where to move them") == true)
    }

    @Test("the last column cannot be removed while it holds cards")
    func lastColumnWithCardsIsKept() async throws {
        let h = try await Harness()
        await h.model.removeColumn(BoardColumn.defaults[1], movingTasksTo: nil)
        await h.model.removeColumn(BoardColumn.defaults[2], movingTasksTo: nil)
        _ = await waitFor { h.model.configuredColumns.count == 1 }
        try await h.addCard("Only card", to: "todo")
        _ = await waitFor { h.model.tasks.count == 1 }

        #expect(!h.model.canRemoveColumn(BoardColumn.defaults[0]))
        await h.model.removeColumn(BoardColumn.defaults[0], movingTasksTo: nil)

        #expect(h.model.configuredColumns.count == 1)
    }

    // MARK: - The board itself

    @Test("the board can rename itself")
    func renameBoard() async throws {
        let h = try await Harness()

        await h.model.rename(to: "  Renamed  ")

        #expect(await waitFor { h.model.board.title == "Renamed" })
        #expect(try await h.boards.board(id: h.model.board.id)?.title == "Renamed")
    }

    @Test("a blank board name is ignored")
    func blankBoardNameIgnored() async throws {
        let h = try await Harness()

        await h.model.rename(to: "   ")

        #expect(h.model.board.title == "Work")
    }

    // The board's rung of the working-directory chain (spec §5); nothing else in the UI sets it.
    @Test("the board's default workspace can be set and cleared")
    func defaultWorkspace() async throws {
        let h = try await Harness()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await WorkspaceStore(database: h.database).create(workspace)

        await h.model.setDefaultWorkspace(workspace.id)
        #expect(await waitFor { h.model.board.defaultWorkspaceId == workspace.id })

        await h.model.setDefaultWorkspace(nil)
        #expect(await waitFor { h.model.board.defaultWorkspaceId == nil })
    }

    @Test("workspaces are offered to pick from")
    func workspacesAreListed() async throws {
        let h = try await Harness()
        try await WorkspaceStore(database: h.database)
            .create(Workspace(name: "API", repoPath: "/dev/api"))

        #expect(await waitFor { h.model.workspaces.map(\.name) == ["API"] })
    }

    // A board is a view onto tasks, never their owner: deleting it must not take the tasks —
    // and later their sessions, which are the valuable history — with it.
    @Test("deleting the board keeps its tasks")
    func deleteBoardKeepsTasks() async throws {
        let h = try await Harness()
        try await h.addCard("Survivor", to: "todo")
        _ = await waitFor { h.model.tasks.count == 1 }
        let taskID = h.model.tasks[0].id

        await h.model.deleteBoard()

        #expect(h.model.isDeleted)
        #expect(try await h.boards.board(id: h.model.board.id) == nil)
        #expect(try await h.tasks.task(id: taskID) != nil)
    }

    @Test("the task count is available for the delete prompt")
    func taskCountForPrompt() async throws {
        let h = try await Harness()
        try await h.addCard("A", to: "todo")
        try await h.addCard("B", to: "doing")

        #expect(await waitFor { h.model.taskCount == 2 })
    }

    @Test("a mirrored board cannot be renamed")
    func mirroredBoardCannotBeRenamed() async throws {
        let h = try await Harness(kind: .jiraMirror)

        await h.model.rename(to: "Nope")

        #expect(h.model.board.title == "Work")
    }

    // MARK: - Orphans

    // A card whose status has no column would be invisible. It gets a column back, and the
    // editor marks it as something to clean up rather than something to configure.
    @Test("a card in an unknown status keeps a column, listed separately from the real ones")
    func orphanStatusGetsColumn() async throws {
        let h = try await Harness()
        try await h.addCard("Legacy", to: "archived")

        #expect(await waitFor { h.model.columns.map(\.id).contains("archived") })
        #expect(!h.model.configuredColumns.map(\.id).contains("archived"))
        #expect(h.model.orphanColumns.map(\.id) == ["archived"])
    }

    @Test("an orphan column is not something the editor can remove")
    func orphanColumnIsNotRemovable() async throws {
        let h = try await Harness()
        try await h.addCard("Legacy", to: "archived")
        _ = await waitFor { !h.model.orphanColumns.isEmpty }

        #expect(!h.model.canRemoveColumn(h.model.orphanColumns[0]))
    }

    // MARK: - Scope and reset

    @Test("columns belong to one board, not to all of them")
    func columnsArePerBoard() async throws {
        let h = try await Harness()
        let other = try await h.boards.create(title: "Other")
        let otherModel = BoardModel(
            board: other,
            tasks: h.tasks,
            boards: h.boards,
            workspaces: WorkspaceStore(database: h.database)
        )
        otherModel.start()
        _ = await waitFor { otherModel.hasLoaded }

        await h.model.addColumn(title: "In Review")
        _ = await waitFor { h.model.configuredColumns.count == 4 }

        #expect(otherModel.configuredColumns == BoardColumn.defaults)
    }

    @Test("a board can be put back on the defaults")
    func resetToDefaults() async throws {
        let h = try await Harness()
        await h.model.addColumn(title: "In Review")
        _ = await waitFor { h.model.configuredColumns.count == 4 }

        await h.model.resetColumnsToDefaults()

        #expect(await waitFor { h.model.configuredColumns == BoardColumn.defaults })
        #expect(try await h.storedColumns() == nil)
    }

    @Test("columns survive a reload from the database")
    func columnsPersist() async throws {
        let h = try await Harness()
        await h.model.addColumn(title: "In Review")
        _ = await waitFor { h.model.configuredColumns.count == 4 }

        let reloaded = try await h.boards.board(id: h.model.board.id)

        #expect(reloaded?.effectiveColumns.map(\.title)
            == ["To Do", "In Progress", "Done", "In Review"])
    }

    // Spec §9: a mirrored board is read-only end to end.
    @Test("a mirrored board's columns cannot be edited")
    func mirroredBoardColumnsAreReadOnly() async throws {
        let h = try await Harness(kind: .jiraMirror)

        #expect(await h.model.addColumn(title: "Nope") == nil)
        await h.model.moveColumns(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        await h.model.removeColumn(BoardColumn.defaults[0], movingTasksTo: nil)

        #expect(h.model.configuredColumns == BoardColumn.defaults)
    }
}

/// Polls until `condition` holds, so tests do not race the observation that feeds the model.
@MainActor
func waitFor(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor
@Suite("What can be edited on a mirror")
struct MirrorBoardEditingTests {

    private struct Harness {
        let database: AppDatabase
        let boards: BoardStore
        let tasks: TaskStore
        let model: BoardModel

        @MainActor
        init(kind: Board.Kind = .jiraMirror, jql: String? = "project = PROJ") async throws {
            let database = try AppDatabase.inMemory()
            self.database = database
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            var board = try await boards.create(title: "PROJ", kind: kind)
            board.jql = jql
            board.lastSyncedAt = Date(timeIntervalSince1970: 1_787_000_000)
            try await boards.update(board)
            model = BoardModel(
                board: board,
                tasks: tasks,
                boards: boards,
                workspaces: WorkspaceStore(database: database)
            )
            model.start()
            _ = await waitFor { model.hasLoaded }
        }

        @MainActor
        func reload() async throws -> Board { try await boards.board(id: model.board.id)! }
    }

    // Spec §9's read-only rule is about what Jira owns. The board's own name, where its agents
    // open, and what it syncs are local decisions the user has to be able to make.
    @Test("a mirror's settings are the user's, even though its contents are not")
    func settingsAreEditable() async throws {
        let h = try await Harness()

        #expect(h.model.canEditSettings)
        #expect(!h.model.canEditCards)
        #expect(!h.model.canEditColumns)
        #expect(h.model.isMirror)
    }

    @Test("a mirror can be renamed")
    func canRename() async throws {
        let h = try await Harness()

        await h.model.rename(to: "Sprint Board")

        #expect(await waitFor { h.model.board.title == "Sprint Board" })
    }

    // The board's rung of the working-directory chain (spec §5) applies to mirrored tasks just
    // as much as to local ones — arguably more, since a Jira task rarely names a repository.
    @Test("a mirror can be given a default workspace")
    func canSetWorkspace() async throws {
        let h = try await Harness()
        // In the harness's own database: a foreign key to a workspace that lives somewhere else
        // is not a workspace at all.
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await WorkspaceStore(database: h.database).create(workspace)

        await h.model.setDefaultWorkspace(workspace.id)

        #expect(await waitFor { h.model.board.defaultWorkspaceId == workspace.id })
    }

    @Test("the query can be changed, which is how a mirror's contents change at all")
    func canEditJQL() async throws {
        let h = try await Harness()

        await h.model.setJQL("project = OTHER AND statusCategory != Done")

        #expect(await waitFor { h.model.board.jql == "project = OTHER AND statusCategory != Done" })
    }

    // A different query means a different set of issues, and an incremental run would only ever
    // add to the old one.
    @Test("changing the query forces the next sync to re-read everything")
    func queryChangeForcesFullSync() async throws {
        let h = try await Harness()

        await h.model.setJQL("project = OTHER")

        #expect(await waitFor { h.model.board.lastSyncedAt == nil })
    }

    @Test("a blank query is refused rather than syncing nothing")
    func blankQueryRefused() async throws {
        let h = try await Harness()

        await h.model.setJQL("   ")

        #expect(h.model.board.jql == "project = PROJ")
    }

    @Test("the sync interval can be set")
    func canSetSyncInterval() async throws {
        let h = try await Harness()

        await h.model.setSyncInterval(900)

        #expect(await waitFor { h.model.board.syncInterval == 900 })
    }

    // Columns on a mirror are replaced on every full sync, so an edit here would be undone
    // without warning. Better to not offer it.
    @Test("a mirror's columns cannot be edited")
    func columnsAreNotEditable() async throws {
        let h = try await Harness()
        let before = h.model.configuredColumns

        #expect(await h.model.addColumn(title: "Extra") == nil)
        await h.model.renameColumn(before[0], to: "Renamed")
        await h.model.moveColumns(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        await h.model.removeColumn(before[0], movingTasksTo: before[1])
        await h.model.resetColumnsToDefaults()

        #expect(h.model.configuredColumns == before)
    }

    // A local board has no query behind it, so there is nothing to edit.
    @Test("a local board has no query to change")
    func localBoardHasNoQuery() async throws {
        let h = try await Harness(kind: .local, jql: nil)

        await h.model.setJQL("project = PROJ")

        #expect(!h.model.isMirror)
        #expect(h.model.board.jql == nil)
        #expect(h.model.canEditColumns)
    }
}
