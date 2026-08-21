import ASDCore
import Foundation
import GRDB
import Testing
import ASDTestSupport
@testable import ASDData

@Suite("NoteStore")
struct NoteStoreTests {

    private func makeStore() throws -> (NoteStore, ProjectStore, AppDatabase) {
        let db = try AppDatabase.inMemory()
        return (NoteStore(database: db), ProjectStore(database: db), db)
    }

    @Test("a new note lands at the end of its siblings")
    func createAppendsAmongSiblings() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")

        let first = try await notes.create(inProject: project.id, title: "Spec")
        let second = try await notes.create(inProject: project.id, title: "Decisions")

        #expect(first.position == 0)
        #expect(second.position == 1)
        #expect(try await notes.notes(inProject: project.id).map(\.title) == ["Spec", "Decisions"])
    }

    @Test("a nested note is positioned among its own siblings, not among the roots")
    func nestedNotesHaveTheirOwnPositions() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let parent = try await notes.create(inProject: project.id, title: "Spec")
        _ = try await notes.create(inProject: project.id, title: "Decisions")

        let child = try await notes.create(inProject: project.id, parentID: parent.id, title: "§4")

        #expect(child.position == 0)
        #expect(child.parentId == parent.id)
    }

    @Test("notes nest arbitrarily deep")
    func nestsDeeply() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")

        var parentID: String?
        for level in 0..<5 {
            parentID = try await notes.create(
                inProject: project.id, parentID: parentID, title: "L\(level)"
            ).id
        }

        let tree = Hierarchy.build(try await notes.notes(inProject: project.id))
        #expect(tree.flatMap(\.flattened).map(\.depth) == [0, 1, 2, 3, 4])
    }

    @Test("a note cannot be created under a parent in another project")
    func rejectsCrossProjectParent() async throws {
        let (notes, projects, _) = try makeStore()
        let first = try await projects.create(title: "Tracker")
        let second = try await projects.create(title: "Website")
        let parent = try await notes.create(inProject: first.id, title: "Spec")

        await #expect(throws: NoteStoreError.differentProject) {
            try await notes.create(inProject: second.id, parentID: parent.id, title: "Stray")
        }
    }

    // Editing a copy the caller is holding means editing whatever the observation last
    // delivered. Both edits below start from the same stale record; neither may be lost.
    @Test("a title edit and a body edit do not overwrite one another")
    func concurrentEditsBothSurvive() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let note = try await notes.create(inProject: project.id, title: "Spec", body: "old")

        try await notes.setTitle("Spec v2", on: note.id)
        try await notes.setBody("new", on: note.id)

        let reloaded = try await notes.note(id: note.id)
        #expect(reloaded?.title == "Spec v2")
        #expect(reloaded?.body == "new")
    }

    @Test("editing stamps updated_at, so a notes list can sort by recency")
    func editStampsUpdatedAt() async throws {
        let (notes, projects, db) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let note = try await notes.create(inProject: project.id, title: "Spec")
        try await db.writer.write { database in
            try database.execute(
                sql: "UPDATE note SET updated_at = ? WHERE id = ?",
                arguments: [Fixtures.referenceDate, note.id]
            )
        }

        try await notes.setBody("written", on: note.id)

        let reloaded = try #require(try await notes.note(id: note.id))
        #expect(reloaded.updatedAt > Fixtures.referenceDate)
    }

    @Test("deleting a note takes its subtree and renumbers the siblings left behind")
    func deleteTakesSubtree() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let first = try await notes.create(inProject: project.id, title: "Spec")
        _ = try await notes.create(inProject: project.id, parentID: first.id, title: "§4")
        let second = try await notes.create(inProject: project.id, title: "Decisions")

        try await notes.delete(id: first.id)

        let remaining = try await notes.notes(inProject: project.id)
        #expect(remaining.map(\.id) == [second.id])
        #expect(remaining.map(\.position) == [0])
    }

    @Test("the descendant count is what the confirmation prompt needs")
    func descendantCountIsTheWholeSubtree() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let root = try await notes.create(inProject: project.id, title: "Spec")
        let child = try await notes.create(inProject: project.id, parentID: root.id, title: "§4")
        _ = try await notes.create(inProject: project.id, parentID: child.id, title: "§4.1")
        _ = try await notes.create(inProject: project.id, title: "Unrelated")

        #expect(try await notes.descendantCount(of: root.id) == 2)
        #expect(try await notes.descendantCount(of: child.id) == 1)
    }

    @Test("moving a note under another reparents it and closes the gap it left")
    func moveReparents() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let a = try await notes.create(inProject: project.id, title: "A")
        let b = try await notes.create(inProject: project.id, title: "B")
        let c = try await notes.create(inProject: project.id, title: "C")

        try await notes.move(noteID: b.id, under: a.id, at: 0)

        let all = try await notes.notes(inProject: project.id)
        let moved = try #require(all.first { $0.id == b.id })
        #expect(moved.parentId == a.id)
        #expect(moved.position == 0)
        #expect(all.filter { $0.parentId == nil }.map(\.id) == [a.id, c.id])
        #expect(all.filter { $0.parentId == nil }.map(\.position) == [0, 1])
    }

    @Test("moving to a place among the same siblings just reorders them")
    func moveWithinSiblingsReorders() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let a = try await notes.create(inProject: project.id, title: "A")
        let b = try await notes.create(inProject: project.id, title: "B")
        let c = try await notes.create(inProject: project.id, title: "C")

        try await notes.move(noteID: c.id, under: nil, at: 0)

        #expect(try await notes.notes(inProject: project.id).map(\.id) == [c.id, a.id, b.id])
    }

    @Test("an index past the end drops the note at the end instead of failing")
    func moveClampsTheIndex() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let a = try await notes.create(inProject: project.id, title: "A")
        let b = try await notes.create(inProject: project.id, title: "B")

        try await notes.move(noteID: a.id, under: nil, at: 99)

        #expect(try await notes.notes(inProject: project.id).map(\.id) == [b.id, a.id])
    }

    // The rows would survive a cycle; the tree would not. Nothing in the UI could reach the
    // branch again, so this is refused at the store rather than repaired afterwards.
    @Test("a note cannot be moved under its own descendant")
    func moveRejectsCycles() async throws {
        let (notes, projects, _) = try makeStore()
        let project = try await projects.create(title: "Tracker")
        let root = try await notes.create(inProject: project.id, title: "A")
        let child = try await notes.create(inProject: project.id, parentID: root.id, title: "A1")
        let grandchild = try await notes.create(inProject: project.id, parentID: child.id, title: "A1x")

        await #expect(throws: NoteStoreError.wouldCreateCycle) {
            try await notes.move(noteID: root.id, under: grandchild.id, at: 0)
        }
        await #expect(throws: NoteStoreError.wouldCreateCycle) {
            try await notes.move(noteID: root.id, under: root.id, at: 0)
        }
        #expect(try await notes.note(id: root.id)?.parentId == nil)
    }

    @Test("a note cannot be moved into a different project's tree")
    func moveRejectsCrossProject() async throws {
        let (notes, projects, _) = try makeStore()
        let first = try await projects.create(title: "Tracker")
        let second = try await projects.create(title: "Website")
        let here = try await notes.create(inProject: first.id, title: "Here")
        let there = try await notes.create(inProject: second.id, title: "There")

        await #expect(throws: NoteStoreError.differentProject) {
            try await notes.move(noteID: here.id, under: there.id, at: 0)
        }
    }

    @Test("notes belong to their project and no other")
    func notesAreScopedToTheirProject() async throws {
        let (notes, projects, _) = try makeStore()
        let first = try await projects.create(title: "Tracker")
        let second = try await projects.create(title: "Website")
        _ = try await notes.create(inProject: first.id, title: "Mine")
        _ = try await notes.create(inProject: second.id, title: "Theirs")

        #expect(try await notes.notes(inProject: first.id).map(\.title) == ["Mine"])
    }
}
