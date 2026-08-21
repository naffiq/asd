import Foundation
import GRDB
import Testing
@testable import ASDData

@Suite("BoardStore")
struct BoardStoreTests {

    private func makeStore() throws -> (BoardStore, AppDatabase) {
        let db = try AppDatabase.inMemory()
        return (BoardStore(database: db), db)
    }

    @Test("a new board lands at the end of the list")
    func createAppendsToEnd() async throws {
        let (store, _) = try makeStore()

        let first = try await store.create(title: "Inbox")
        let second = try await store.create(title: "Work")

        #expect(first.position < second.position)
        #expect(try await store.all().map(\.title) == ["Inbox", "Work"])
    }

    @Test("boards come back in position order, not insertion order")
    func listsInPositionOrder() async throws {
        let (store, db) = try makeStore()
        _ = try await store.create(title: "A")
        let b = try await store.create(title: "B")

        try await db.writer.write { database in
            var moved = b
            moved.position = -1
            try moved.update(database)
        }

        #expect(try await store.all().map(\.title) == ["B", "A"])
    }

    @Test("a board created without a kind is local")
    func defaultsToLocal() async throws {
        let (store, _) = try makeStore()

        let board = try await store.create(title: "Inbox")

        #expect(board.kind == .local)
        #expect(!board.isReadOnly)
    }

    @Test("renaming persists")
    func renamePersists() async throws {
        let (store, _) = try makeStore()
        var board = try await store.create(title: "Inbox")

        board.title = "Renamed"
        try await store.update(board)

        #expect(try await store.board(id: board.id)?.title == "Renamed")
    }

    @Test("deleting a board removes it and closes the gap in positions")
    func deleteRenumbers() async throws {
        let (store, _) = try makeStore()
        let a = try await store.create(title: "A")
        _ = try await store.create(title: "B")
        _ = try await store.create(title: "C")

        try await store.delete(id: a.id)

        let remaining = try await store.all()
        #expect(remaining.map(\.title) == ["B", "C"])
        #expect(remaining.map(\.position) == [0, 1])
    }

    @Test("reordering rewrites positions to match the given order")
    func reorder() async throws {
        let (store, _) = try makeStore()
        let a = try await store.create(title: "A")
        let b = try await store.create(title: "B")
        let c = try await store.create(title: "C")

        try await store.reorder(ids: [c.id, a.id, b.id])

        #expect(try await store.all().map(\.title) == ["C", "A", "B"])
    }

    // A drag that races a delete, or a stale list from the UI, must not scramble the rest.
    @Test("reordering ignores unknown ids and keeps boards it was not told about")
    func reorderToleratesStaleInput() async throws {
        let (store, _) = try makeStore()
        let a = try await store.create(title: "A")
        let b = try await store.create(title: "B")
        _ = try await store.create(title: "C")

        try await store.reorder(ids: [b.id, "deleted-board", a.id])

        #expect(try await store.all().map(\.title) == ["B", "A", "C"])
    }

    @Test("a board can point at a default workspace")
    func defaultWorkspace() async throws {
        let (store, db) = try makeStore()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await db.writer.write { try workspace.insert($0) }

        var board = try await store.create(title: "PROJ")
        board.defaultWorkspaceId = workspace.id
        try await store.update(board)

        #expect(try await store.board(id: board.id)?.defaultWorkspaceId == workspace.id)
    }

    // Spec §10: deleting a workspace must not take boards with it — the board simply loses its
    // default and asks where to open next time.
    @Test("deleting a workspace clears the board's default instead of deleting the board")
    func deletingWorkspaceClearsDefault() async throws {
        let (store, db) = try makeStore()
        let workspace = Workspace(name: "API", repoPath: "/dev/api")
        try await db.writer.write { try workspace.insert($0) }

        var board = try await store.create(title: "PROJ")
        board.defaultWorkspaceId = workspace.id
        try await store.update(board)

        try await db.writer.write { _ = try workspace.delete($0) }

        let reloaded = try await store.board(id: board.id)
        #expect(reloaded != nil)
        #expect(reloaded?.defaultWorkspaceId == nil)
    }

    @Test("asking for a board that is not there returns nil rather than throwing")
    func missingBoardIsNil() async throws {
        let (store, _) = try makeStore()

        #expect(try await store.board(id: "nope") == nil)
    }

    // Drives the SwiftUI list: every write must reach observers without an explicit refresh.
    @Test("observers see the current list and every change after it")
    func observationEmitsChanges() async throws {
        let (store, _) = try makeStore()
        _ = try await store.create(title: "First")

        var iterator = store.observeAll().makeAsyncIterator()

        let initial = try await iterator.next()
        #expect(initial?.map(\.title) == ["First"])

        _ = try await store.create(title: "Second")

        let afterInsert = try await iterator.next()
        #expect(afterInsert?.map(\.title) == ["First", "Second"])
    }
}
