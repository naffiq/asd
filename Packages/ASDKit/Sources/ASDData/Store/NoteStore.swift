import ASDCore
import Foundation
import GRDB

/// What a note write can refuse to do.
public enum NoteStoreError: Error, Equatable, Sendable {
    case notFound
    /// The destination is the note itself or one of its own descendants. Allowing it would
    /// detach the whole branch: the rows survive, the tree loses them, and nothing in the UI can
    /// reach them again.
    case wouldCreateCycle
    /// The destination parent belongs to a different project. Notes never straddle projects.
    case differentProject
}

/// Notes under a project, nested arbitrarily deep.
public struct NoteStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Reads

    /// Every note in the project, flat, siblings in order. `Hierarchy.build` turns it into a tree.
    public func notes(inProject projectID: String) async throws -> [Note] {
        try await database.reader.read { try Self.fetchNotes(inProject: projectID, $0) }
    }

    public func note(id: String) async throws -> Note? {
        try await database.reader.read { try Note.fetchOne($0, key: id) }
    }

    public func observeNotes(inProject projectID: String) -> AsyncValueObservation<[Note]> {
        ValueObservation
            .tracking { try Self.fetchNotes(inProject: projectID, $0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func observeNote(id: String) -> AsyncValueObservation<Note?> {
        ValueObservation
            .tracking { try Note.fetchOne($0, key: id) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// How many notes a delete would take with it, for the confirmation prompt. Excludes the
    /// note itself.
    public func descendantCount(of noteID: String) async throws -> Int {
        try await database.reader.read { db in
            guard let note = try Note.fetchOne(db, key: noteID) else { return 0 }
            let siblings = try Self.fetchNotes(inProject: note.projectId, db)
            return Hierarchy.descendants(of: noteID, in: siblings).count
        }
    }

    // MARK: - Writes

    /// Appends a note at the end of its siblings.
    @discardableResult
    public func create(
        inProject projectID: String,
        parentID: String? = nil,
        title: String,
        body: String? = nil
    ) async throws -> Note {
        try await database.writer.write { db in
            if let parentID {
                guard let parent = try Note.fetchOne(db, key: parentID) else {
                    throw NoteStoreError.notFound
                }
                guard parent.projectId == projectID else { throw NoteStoreError.differentProject }
            }

            let nextPosition = try Int.fetchOne(
                db,
                sql: """
                    SELECT coalesce(max(position) + 1, 0) FROM note
                    WHERE project_id = ? AND parent_id IS ?
                    """,
                arguments: [projectID, parentID]
            ) ?? 0

            let note = Note(
                projectId: projectID,
                parentId: parentID,
                title: title,
                body: body,
                position: nextPosition
            )
            try note.insert(db)
            return note
        }
    }

    // Every edit below reads and writes inside the transaction. Editing a copy the caller is
    // holding means editing whatever the observation last delivered — two quick edits then each
    // compute their version of the record from the same stale copy and the first one is lost.

    public func setTitle(_ title: String, on noteID: String) async throws {
        try await mutate(noteID) { $0.title = title }
    }

    public func setBody(_ body: String?, on noteID: String) async throws {
        try await mutate(noteID) { $0.body = body }
    }

    /// Deletes the note and everything nested under it. The count to warn about first comes from
    /// `descendantCount(of:)`.
    public func delete(id: String) async throws {
        try await database.writer.write { db in
            guard let note = try Note.fetchOne(db, key: id) else { return }
            // The subtree goes by cascade; only the siblings left behind need renumbering.
            _ = try Note.deleteOne(db, key: id)
            try Self.renumber(inProject: note.projectId, parentID: note.parentId, db)
        }
    }

    /// Moves a note to `index` among the children of `newParentID` — nil for the top level.
    ///
    /// `index` counts siblings at the destination, which is what a drop reports. Out-of-range
    /// values are clamped: dropping below the last note legitimately reports one past the end.
    public func move(
        noteID: String,
        under newParentID: String?,
        at index: Int
    ) async throws {
        try await database.writer.write { db in
            guard let note = try Note.fetchOne(db, key: noteID) else {
                throw NoteStoreError.notFound
            }
            let all = try Self.fetchNotes(inProject: note.projectId, db)

            if let newParentID {
                guard let parent = try Note.fetchOne(db, key: newParentID) else {
                    throw NoteStoreError.notFound
                }
                guard parent.projectId == note.projectId else {
                    throw NoteStoreError.differentProject
                }
            }
            guard Hierarchy.canReparent(noteID, under: newParentID, in: all) else {
                throw NoteStoreError.wouldCreateCycle
            }

            let oldParentID = note.parentId
            var destination = all
                .filter { $0.parentId == newParentID && $0.id != noteID }
                .map(\.id)
            destination.insert(noteID, at: min(max(index, 0), destination.count))

            if oldParentID != newParentID {
                var moved = note
                moved.parentId = newParentID
                moved.updatedAt = .storableNow
                try moved.update(db)
                try Self.write(order: all.filter { $0.parentId == oldParentID && $0.id != noteID }.map(\.id), db)
            }
            try Self.write(order: destination, db)
        }
    }

    // MARK: - Helpers

    private func mutate(_ noteID: String, _ change: @Sendable (inout Note) -> Void) async throws {
        try await database.writer.write { db in
            guard var note = try Note.fetchOne(db, key: noteID) else {
                throw NoteStoreError.notFound
            }
            change(&note)
            note.updatedAt = .storableNow
            try note.update(db)
        }
    }

    /// Flat, ordered so that siblings come out in `position` order. The tree is built from this
    /// in `ASDCore`, where the nesting rules can be tested without a database.
    private static func fetchNotes(inProject projectID: String, _ db: Database) throws -> [Note] {
        try Note.fetchAll(
            db,
            sql: """
                SELECT * FROM note
                WHERE project_id = ?
                ORDER BY position, created_at
                """,
            arguments: [projectID]
        )
    }

    private static func write(order noteIDs: [String], _ db: Database) throws {
        for (position, noteID) in noteIDs.enumerated() {
            try db.execute(
                sql: "UPDATE note SET position = ? WHERE id = ?",
                arguments: [position, noteID]
            )
        }
    }

    private static func renumber(inProject projectID: String, parentID: String?, _ db: Database) throws {
        let siblings = try fetchNotes(inProject: projectID, db).filter { $0.parentId == parentID }
        try write(order: siblings.map(\.id), db)
    }
}
