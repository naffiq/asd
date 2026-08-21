import Foundation
import GRDB
import Testing
import ASDTestSupport
@testable import ASDData

@Suite("ProjectStore")
struct ProjectStoreTests {

    private func makeStore() throws -> (ProjectStore, BoardStore, AppDatabase) {
        let db = try AppDatabase.inMemory()
        return (ProjectStore(database: db), BoardStore(database: db), db)
    }

    @Test("a new project lands at the end of the list")
    func createAppendsToEnd() async throws {
        let (store, _, _) = try makeStore()

        let first = try await store.create(title: "Tracker")
        let second = try await store.create(title: "Website")

        #expect(first.position < second.position)
        #expect(try await store.all().map(\.title) == ["Tracker", "Website"])
    }

    @Test("renaming persists without touching the rest of the record")
    func renamePersists() async throws {
        let (store, _, _) = try makeStore()
        let project = try await store.create(title: "Tracker", summary: "The one with the agents")

        try await store.rename(project.id, to: "ASD Tracker")

        let reloaded = try await store.project(id: project.id)
        #expect(reloaded?.title == "ASD Tracker")
        #expect(reloaded?.summary == "The one with the agents")
    }

    @Test("boards come back in the order the project puts them in")
    func boardsKeepProjectOrder() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let a = try await boards.create(title: "A")
        let b = try await boards.create(title: "B")

        try await store.addBoard(b.id, to: project.id)
        try await store.addBoard(a.id, to: project.id)

        #expect(try await store.boards(inProject: project.id).map(\.title) == ["B", "A"])
    }

    @Test("adding a board twice leaves it there once")
    func addIsIdempotent() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let board = try await boards.create(title: "A")

        try await store.addBoard(board.id, to: project.id)
        try await store.addBoard(board.id, to: project.id)

        #expect(try await store.boards(inProject: project.id).count == 1)
    }

    // A project gathers boards, it does not own them — the same relationship a board has with
    // its tasks. This is the invariant people most fear the app is getting wrong.
    @Test("removing a board from a project does not delete the board")
    func removingBoardKeepsIt() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let other = try await store.create(title: "Website")
        let board = try await boards.create(title: "A")
        try await store.addBoard(board.id, to: project.id)
        try await store.addBoard(board.id, to: other.id)

        try await store.removeBoard(board.id, from: project.id)

        #expect(try await store.boards(inProject: project.id).isEmpty)
        #expect(try await boards.board(id: board.id)?.title == "A")
        #expect(try await store.boards(inProject: other.id).map(\.title) == ["A"])
    }

    // The window is always scoped to a project, so a board in no project is a board the sidebar
    // can never show again.
    @Test("a board cannot be removed from its only project")
    func removingLastMembershipIsRefused() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let board = try await boards.create(title: "A")
        try await store.addBoard(board.id, to: project.id)

        await #expect(throws: ProjectStoreError.wouldStrandBoard) {
            try await store.removeBoard(board.id, from: project.id)
        }
        #expect(try await store.boards(inProject: project.id).map(\.title) == ["A"])
    }

    @Test("membership counts say which boards are down to their last project")
    func membershipCounts() async throws {
        let (store, boards, db) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let other = try await store.create(title: "Website")
        let only = try await boards.create(title: "Only")
        let shared = try await boards.create(title: "Shared")
        try await store.addBoard(only.id, to: project.id)
        try await store.addBoard(shared.id, to: project.id)
        try await store.addBoard(shared.id, to: other.id)

        let counts = try await db.reader.read { database -> [String: Int] in
            try Row.fetchAll(
                database,
                sql: """
                    SELECT board_id, count(*) AS memberships FROM project_board
                    WHERE board_id IN (SELECT board_id FROM project_board WHERE project_id = ?)
                    GROUP BY board_id
                    """,
                arguments: [project.id]
            ).reduce(into: [:]) { $0[$1["board_id"] as String] = $1["memberships"] as Int }
        }

        #expect(counts[only.id] == 1)
        #expect(counts[shared.id] == 2)
    }

    // Unfiled boards appear two ways: they existed before projects did, and a deleted project
    // can leave its own behind. Either way they must land somewhere reachable.
    @Test("boards in no project are adopted, and ones already filed are left alone")
    func adoptsOrphanBoards() async throws {
        let (store, boards, _) = try makeStore()
        let home = try await store.create(title: "Tracker")
        let other = try await store.create(title: "Website")
        let orphan = try await boards.create(title: "Unfiled")
        let filed = try await boards.create(title: "Filed")
        try await store.addBoard(filed.id, to: other.id)

        let adopted = try await store.adoptOrphanBoards(into: home.id)

        #expect(adopted.map(\.title) == ["Unfiled"])
        #expect(try await store.boards(inProject: home.id).map(\.title) == ["Unfiled"])
        #expect(try await store.boards(inProject: other.id).map(\.title) == ["Filed"])
        #expect(orphan.id == adopted.first?.id)
    }

    @Test("adopting into a project that is gone changes nothing")
    func adoptionNeedsARealProject() async throws {
        let (store, boards, _) = try makeStore()
        _ = try await boards.create(title: "Unfiled")

        #expect(try await store.adoptOrphanBoards(into: "ghost").isEmpty)
    }

    @Test("summaries carry the counts the switcher shows")
    func summariesCountBoardsAndNotes() async throws {
        let (store, boards, db) = try makeStore()
        let notes = NoteStore(database: db)
        let project = try await store.create(title: "Tracker")
        _ = try await store.create(title: "Empty")
        let board = try await boards.create(title: "A")
        try await store.addBoard(board.id, to: project.id)
        let root = try await notes.create(inProject: project.id, title: "Spec")
        _ = try await notes.create(inProject: project.id, parentID: root.id, title: "§4")

        let summaries = try await store.summaries()

        #expect(summaries.map(\.project.title) == ["Tracker", "Empty"])
        #expect(summaries[0].boardCount == 1)
        // Nested notes count too: the number is "how much is in here", not "how many roots".
        #expect(summaries[0].noteCount == 2)
        #expect(summaries[1].boardCount == 0)
        #expect(summaries[1].noteCount == 0)
    }

    @Test("deleting a project leaves its boards alone")
    func deletingProjectKeepsBoards() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let board = try await boards.create(title: "A")
        try await store.addBoard(board.id, to: project.id)

        try await store.delete(id: project.id)

        #expect(try await boards.all().map(\.title) == ["A"])
    }

    @Test("one board can be gathered by two projects at once")
    func boardCanBeSharedBetweenProjects() async throws {
        let (store, boards, _) = try makeStore()
        let first = try await store.create(title: "Tracker")
        let second = try await store.create(title: "Website")
        let board = try await boards.create(title: "Shared")

        try await store.addBoard(board.id, to: first.id)
        try await store.addBoard(board.id, to: second.id)

        #expect(try await store.projects(forBoard: board.id).map(\.title) == ["Tracker", "Website"])
    }

    @Test("a deleted project closes the gap it leaves in the positions")
    func deleteRenumbers() async throws {
        let (store, _, _) = try makeStore()
        let first = try await store.create(title: "A")
        _ = try await store.create(title: "B")
        _ = try await store.create(title: "C")

        try await store.delete(id: first.id)

        #expect(try await store.all().map(\.position) == [0, 1])
    }

    @Test("reordering ignores ids that are gone and keeps unmentioned projects at the end")
    func reorderToleratesStaleInput() async throws {
        let (store, _, _) = try makeStore()
        let a = try await store.create(title: "A")
        let b = try await store.create(title: "B")
        let c = try await store.create(title: "C")

        try await store.reorder(ids: [c.id, "ghost", a.id])

        #expect(try await store.all().map(\.title) == ["C", "A", "B"])
        #expect(b.id == (try await store.all().last?.id))
    }

    @Test("reordering boards inside a project survives a stale list the same way")
    func reorderBoardsToleratesStaleInput() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let a = try await boards.create(title: "A")
        let b = try await boards.create(title: "B")
        let c = try await boards.create(title: "C")
        for board in [a, b, c] { try await store.addBoard(board.id, to: project.id) }

        try await store.reorderBoards(ids: [c.id, "ghost", a.id], in: project.id)

        #expect(try await store.boards(inProject: project.id).map(\.title) == ["C", "A", "B"])
    }

    @Test("a board deleted elsewhere simply falls out of the project")
    func deletedBoardLeavesTheProject() async throws {
        let (store, boards, _) = try makeStore()
        let project = try await store.create(title: "Tracker")
        let board = try await boards.create(title: "A")
        let kept = try await boards.create(title: "B")
        try await store.addBoard(board.id, to: project.id)
        try await store.addBoard(kept.id, to: project.id)

        try await boards.delete(id: board.id)

        #expect(try await store.boards(inProject: project.id).map(\.title) == ["B"])
    }
}
