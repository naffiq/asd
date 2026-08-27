import ASDCore
import ASDData
import Foundation
import Observation

/// One project: the boards it gathers and the notes written under it.
///
/// A project references its boards and owns its notes. Everything here keeps that split visible,
/// because "remove board" and "delete note" mean very different things to the person clicking.
@Observable
@MainActor
public final class ProjectModel {
    public private(set) var project: Project

    /// The boards this project gathers, in project order.
    public private(set) var boards: [Board] = []
    /// Every board there is, so the picker can offer the ones not gathered yet.
    public private(set) var allBoards: [Board] = []
    /// For each board here, how many projects it is in. A board down to its last one cannot be
    /// removed from it — it would be left in no project, and so shown nowhere.
    public private(set) var boardMembership: [String: Int] = [:]
    /// Ids of every task on this project's boards. What decides whether a session — and so a
    /// terminal — belongs here.
    public private(set) var taskIDs: Set<String> = []
    /// Flat and ordered; `noteTree` is the shape the outline draws.
    public private(set) var notes: [Note] = []
    public private(set) var noteTree: [HierarchyNode<Note>] = []
    public private(set) var selectedNoteID: String?
    /// The note whose deletion is waiting on an answer.
    ///
    /// Model state rather than a message to the screen: the sidebar can ask to delete a note that
    /// is not the one on screen, and a message posted before that screen exists is simply lost.
    public private(set) var notePendingDelete: Note?

    /// Session states per board, for the sidebar's badges. Empty without a session store.
    public private(set) var boardSessionStates: [String: [SessionState: Int]] = [:]

    public private(set) var lastError: String?
    public private(set) var hasLoaded = false
    /// True once the project is gone, so the screen can close itself.
    public private(set) var isDeleted = false

    private let projects: ProjectStore
    private let notesStore: NoteStore
    private let boardsStore: BoardStore
    /// Optional: a project is a working project without one, it just has no badges. Most of the
    /// suite builds a model this way.
    private let sessionsStore: SessionStore?

    private nonisolated let projectObservation = ObservationHandle()
    private nonisolated let boardObservation = ObservationHandle()
    private nonisolated let allBoardsObservation = ObservationHandle()
    private nonisolated let noteObservation = ObservationHandle()
    private nonisolated let taskObservation = ObservationHandle()
    private nonisolated let membershipObservation = ObservationHandle()
    private nonisolated let sessionObservation = ObservationHandle()

    /// The body the user is typing, and the note it belongs to. Held until it is flushed so a
    /// keystroke does not become a transaction.
    private var pendingBody: (noteID: String, text: String)?
    private var pendingBodyTask: Task<Void, Never>?

    /// How long typing pauses before the body is written.
    private let bodySaveDelay: Duration

    public init(
        project: Project,
        projects: ProjectStore,
        notes: NoteStore,
        boards: BoardStore,
        sessions: SessionStore? = nil,
        bodySaveDelay: Duration = .milliseconds(400)
    ) {
        self.project = project
        self.projects = projects
        self.notesStore = notes
        self.boardsStore = boards
        self.sessionsStore = sessions
        self.bodySaveDelay = bodySaveDelay
    }

    deinit {
        projectObservation.cancel()
        boardObservation.cancel()
        allBoardsObservation.cancel()
        noteObservation.cancel()
        taskObservation.cancel()
        membershipObservation.cancel()
        sessionObservation.cancel()
    }

    public func start() {
        projectObservation.start { [projects, project] in
            Task {
                do {
                    for try await updated in projects.observeProject(id: project.id) {
                        guard let updated else {
                            self.isDeleted = true
                            continue
                        }
                        self.project = updated
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        boardObservation.start { [projects, project] in
            Task {
                do {
                    for try await boards in projects.observeBoards(inProject: project.id) {
                        self.boards = boards
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        allBoardsObservation.start { [boardsStore] in
            Task {
                do {
                    for try await boards in boardsStore.observeAll() {
                        self.allBoards = boards
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        membershipObservation.start { [projects, project] in
            Task {
                do {
                    for try await counts in projects.observeBoardMembership(inProject: project.id) {
                        self.boardMembership = counts
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        taskObservation.start { [projects, project] in
            Task {
                do {
                    for try await ids in projects.observeTaskIDs(inProject: project.id) {
                        self.taskIDs = ids
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        noteObservation.start { [notesStore, project] in
            Task {
                do {
                    for try await notes in notesStore.observeNotes(inProject: project.id) {
                        self.notes = notes
                        self.noteTree = Hierarchy.build(notes)
                        self.pruneSelection()
                        self.hasLoaded = true
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        if let sessionsStore {
            sessionObservation.start {
                Task {
                    do {
                        for try await counts in sessionsStore.observeStatesByBoard() {
                            self.boardSessionStates = counts
                        }
                    } catch {
                        self.lastError = String(describing: error)
                    }
                }
            }
        }
    }

    public func stop() {
        projectObservation.cancel()
        boardObservation.cancel()
        allBoardsObservation.cancel()
        noteObservation.cancel()
        taskObservation.cancel()
        membershipObservation.cancel()
        sessionObservation.cancel()
    }

    // MARK: - What a board in the sidebar is doing

    /// The one thing worth putting beside a board's name: its most urgent state, and how many
    /// cards are in it.
    ///
    /// Only the states that want something from a person qualify. A board with nine ended
    /// sessions is not asking for anything, and a sidebar where every row carries a badge is a
    /// sidebar with no badges — the whole value of the mark is that it is rare.
    public func attention(onBoard boardID: String) -> (state: SessionState, count: Int)? {
        guard let counts = boardSessionStates[boardID] else { return nil }
        for state in SessionState.byUrgency where Self.badged.contains(state) {
            if let count = counts[state], count > 0 { return (state, count) }
        }
        return nil
    }

    private static let badged: Set<SessionState> = [
        .waitingInput, .running, .starting, .failed,
    ]

    // MARK: - The project itself

    public func rename(to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != project.title else { return }
        await perform { try await projects.rename(project.id, to: trimmed) }
    }

    public func setSummary(_ summary: String) async {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : trimmed
        guard value != project.summary else { return }
        await perform { try await projects.setSummary(value, on: project.id) }
    }

    /// Deletes the project and its notes. Its boards survive — a project gathers boards, it
    /// never owns them.
    public func deleteProject() async {
        await perform { try await projects.delete(id: project.id) }
        isDeleted = true
    }

    /// What the delete prompt has to say plainly, so nobody avoids the button out of fear.
    public var deleteExplanation: String {
        let boardPart = boards.isEmpty
            ? "No boards are gathered here."
            : "Its \(boards.count) \(boards.count == 1 ? "board is" : "boards are") not deleted — any left without a project move to the one you land in."
        let notePart = notes.isEmpty
            ? "It has no notes."
            : "Its \(notes.count) \(notes.count == 1 ? "note" : "notes") will be deleted."
        return "\(boardPart) \(notePart)"
    }

    // MARK: - Boards

    /// Boards not yet gathered here, for the "Add Board" menu.
    public var boardsAvailableToAdd: [Board] {
        let gathered = Set(boards.map(\.id))
        return allBoards.filter { !gathered.contains($0.id) }
    }

    /// Creates a board and gathers it here in one step. Creating a board while inside a project
    /// and finding it outside would be a small betrayal every time.
    ///
    /// The sidebar's "New Board" goes through `NewBoardModel` instead, which asks for the columns
    /// and the workspace too, and then calls `addBoard` — this stays as the one-argument path.
    @discardableResult
    public func createBoard(title: String) async -> Board? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let board = await perform({ try await boardsStore.create(title: trimmed) }) else {
            return nil
        }
        await perform { try await projects.addBoard(board.id, to: project.id) }
        return board
    }

    public func addBoard(_ board: Board) async {
        await perform { try await projects.addBoard(board.id, to: project.id) }
    }

    /// Whether the board can leave this project — that is, whether it has another one to be in.
    public func canRemoveBoard(_ board: Board) -> Bool {
        (boardMembership[board.id] ?? 1) > 1
    }

    /// Takes the board out of the project. The board itself, its columns and its tasks are
    /// untouched — which is why this needs no confirmation.
    ///
    /// Refused when this is its only project: the sidebar always shows one project, so a board
    /// in none would be gone from the app while still sitting in the database.
    public func removeBoard(_ board: Board) async {
        guard canRemoveBoard(board) else {
            lastError = "\u{201C}\(board.title)\u{201D} is only in this project. Add it to another project first, or delete the board itself."
            return
        }
        await perform { try await projects.removeBoard(board.id, from: project.id) }
    }

    public func moveBoards(fromOffsets source: IndexSet, toOffset destination: Int) async {
        let ids = boards.moving(fromOffsets: source, toOffset: destination).map(\.id)
        await perform { try await projects.reorderBoards(ids: ids, in: project.id) }
    }

    // MARK: - Notes

    public var selectedNote: Note? {
        guard let selectedNoteID else { return nil }
        return notes.first { $0.id == selectedNoteID }
    }

    /// Selects a note, writing out whatever was being typed in the previous one first. Without
    /// the flush the last keystrokes before a click land nowhere.
    public func select(noteID: String?) async {
        await flushPendingBody()
        selectedNoteID = noteID
    }

    /// Adds a note, nested under `parentID` when given, and selects it so it can be named.
    @discardableResult
    public func addNote(title: String = "Untitled", under parentID: String? = nil) async -> Note? {
        await flushPendingBody()
        let note = await perform {
            try await notesStore.create(inProject: project.id, parentID: parentID, title: title)
        }
        if let note { selectedNoteID = note.id }
        return note
    }

    public func renameNote(_ noteID: String, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard notes.first(where: { $0.id == noteID })?.title != trimmed else { return }
        await perform { try await notesStore.setTitle(trimmed, on: noteID) }
    }

    /// Takes a keystroke. The write happens once typing pauses, or when the note loses focus —
    /// a transaction per character would wake every observation on the table.
    public func editBody(_ text: String, for noteID: String) {
        pendingBody = (noteID, text)
        pendingBodyTask?.cancel()
        pendingBodyTask = Task { [bodySaveDelay] in
            try? await Task.sleep(for: bodySaveDelay)
            guard !Task.isCancelled else { return }
            // Let go of the handle before flushing. Otherwise the flush cancels the task that
            // called it, and the write it is awaiting fails with a CancellationError.
            self.pendingBodyTask = nil
            await self.flushPendingBody()
        }
    }

    /// Writes out the body being typed, if any. Called when the note changes, when the screen
    /// goes away, and by the debounce above.
    public func flushPendingBody() async {
        pendingBodyTask?.cancel()
        pendingBodyTask = nil
        guard let pending = pendingBody else { return }
        pendingBody = nil
        guard notes.first(where: { $0.id == pending.noteID })?.body != pending.text else { return }
        await perform { try await notesStore.setBody(pending.text, on: pending.noteID) }
    }

    /// The text to show for `note` — what is being typed, if that is this note, or what is stored.
    public func body(of note: Note) -> String {
        if let pendingBody, pendingBody.noteID == note.id { return pendingBody.text }
        return note.body ?? ""
    }

    /// How many notes a delete would take besides the one clicked. The prompt needs this: a
    /// nested note takes its whole branch with it.
    public func descendantCount(of noteID: String) -> Int {
        Hierarchy.descendants(of: noteID, in: notes).count
    }

    /// Asks for the note to be deleted. The prompt is drawn by whoever is showing the note.
    public func requestDelete(noteID: String) {
        notePendingDelete = notes.first { $0.id == noteID }
    }

    public func cancelDelete() {
        notePendingDelete = nil
    }

    /// Deletes the note the prompt was raised for.
    public func confirmDelete() async {
        guard let pending = notePendingDelete else { return }
        notePendingDelete = nil
        await deleteNote(pending.id)
    }

    /// Deletes the note and everything under it.
    public func deleteNote(_ noteID: String) async {
        let removed = Hierarchy.descendants(of: noteID, in: notes).union([noteID])
        await perform { try await notesStore.delete(id: noteID) }
        if let selectedNoteID, removed.contains(selectedNoteID) {
            self.selectedNoteID = nil
        }
    }

    /// Moves a note under `parentID` at `index` among that parent's children.
    ///
    /// A move that would nest a note inside its own branch is refused by the store; the message
    /// says so rather than silently doing nothing.
    public func moveNote(_ noteID: String, under parentID: String?, at index: Int) async {
        guard Hierarchy.canReparent(noteID, under: parentID, in: notes) else {
            lastError = "A note cannot be moved inside itself."
            return
        }
        await perform { try await notesStore.move(noteID: noteID, under: parentID, at: index) }
    }

    /// Moves a note one level up, to sit just after its former parent. The outline's only
    /// keyboard-reachable restructuring, and the one people reach for most.
    public func outdentNote(_ noteID: String) async {
        guard let note = notes.first(where: { $0.id == noteID }),
              let parentID = note.parentId,
              let parent = notes.first(where: { $0.id == parentID })
        else { return }

        let grandparentID = parent.parentId
        let siblings = notes.filter { $0.parentId == grandparentID && $0.id != noteID }
        let index = (siblings.firstIndex { $0.id == parentID }).map { $0 + 1 } ?? siblings.count
        await moveNote(noteID, under: grandparentID, at: index)
    }

    /// Nests a note under the sibling above it — the other half of outdent.
    public func indentNote(_ noteID: String) async {
        guard let note = notes.first(where: { $0.id == noteID }) else { return }
        let siblings = notes.filter { $0.parentId == note.parentId }
        guard let position = siblings.firstIndex(where: { $0.id == noteID }), position > 0 else {
            return
        }
        let newParent = siblings[position - 1]
        let index = notes.filter { $0.parentId == newParent.id }.count
        await moveNote(noteID, under: newParent.id, at: index)
    }

    // MARK: - Terminals

    /// Splits open terminals into the ones that belong to this project and the ones that do not.
    ///
    /// The second half is never dropped. A terminal vanishing from the sidebar because the window
    /// moved to another project reads exactly like the agent having died, which is the one thing
    /// this app must never imply (spec §7).
    public func splitTerminals(_ sessions: [Session]) -> (here: [Session], elsewhere: [Session]) {
        var here: [Session] = []
        var elsewhere: [Session] = []
        for session in sessions {
            if let taskID = session.taskId, taskIDs.contains(taskID) {
                here.append(session)
            } else {
                elsewhere.append(session)
            }
        }
        return (here, elsewhere)
    }

    // MARK: - Internals

    /// The notes from the root down to `noteID`, for a breadcrumb. Empty when the note is gone.
    public func path(to noteID: String) -> [Note] {
        var byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var path: [Note] = []
        var current: String? = noteID
        while let id = current, let note = byID.removeValue(forKey: id) {
            // Removing as we go: a cycle in the stored rows would otherwise loop forever.
            path.insert(note, at: 0)
            current = note.parentId
        }
        return path
    }

    /// Keeps the selection pointing at a note that still exists — one deleted from another
    /// screen would otherwise leave the editor showing a ghost.
    private func pruneSelection() {
        if let pending = notePendingDelete, !notes.contains(where: { $0.id == pending.id }) {
            notePendingDelete = nil
        }
        guard let selectedNoteID else { return }
        if !notes.contains(where: { $0.id == selectedNoteID }) {
            self.selectedNoteID = nil
        }
    }

    @discardableResult
    private func perform<T>(_ work: @MainActor () async throws -> T) async -> T? {
        do {
            let result = try await work()
            lastError = nil
            return result
        } catch let error as NoteStoreError {
            lastError = Self.message(for: error)
            return nil
        } catch let error as ProjectStoreError {
            lastError = Self.message(for: error)
            return nil
        } catch {
            lastError = String(describing: error)
            return nil
        }
    }

    private static func message(for error: NoteStoreError) -> String {
        switch error {
        case .notFound: "That note is no longer there."
        case .wouldCreateCycle: "A note cannot be moved inside itself."
        case .differentProject: "A note cannot be moved to another project."
        }
    }

    private static func message(for error: ProjectStoreError) -> String {
        switch error {
        case .wouldStrandBoard:
            "That board is only in this project. Add it to another project first, or delete the board itself."
        }
    }
}
