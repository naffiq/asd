import ASDCore
import ASDData
import Foundation
import Observation

/// One board: its columns and the cards in them.
///
/// Columns belong to the board, so two boards can run different workflows.
@Observable
@MainActor
public final class BoardModel {
    public private(set) var board: Board

    public private(set) var tasks: [TaskItem] = []
    /// The board's columns plus one for every status that has cards but no column, so no card is
    /// ever invisible.
    public private(set) var columns: [BoardColumn] = []
    public private(set) var lastError: String?
    public private(set) var hasLoaded = false

    /// Workspaces available as this board's default, for the settings screen.
    public private(set) var workspaces: [Workspace] = []
    /// Session chips per task id, for the cards (spec §10). Empty when the board was built
    /// without a session store.
    public private(set) var sessionTallies: [String: [SessionTally]] = [:]
    /// The one session each card speaks for — what it is doing, on which branch, since when.
    /// Empty when the board was built without a session store.
    public private(set) var sessionHighlights: [String: SessionHighlight] = [:]
    /// True once the board is gone, so the settings screen can close itself.
    public private(set) var isDeleted = false

    private let tasksStore: TaskStore
    private let boardsStore: BoardStore
    private let workspacesStore: WorkspaceStore
    private let sessionsStore: SessionStore?
    private nonisolated let taskObservation = ObservationHandle()
    private nonisolated let boardObservation = ObservationHandle()
    private nonisolated let workspaceObservation = ObservationHandle()
    private nonisolated let sessionObservation = ObservationHandle()

    public init(
        board: Board,
        tasks: TaskStore,
        boards: BoardStore,
        workspaces: WorkspaceStore,
        sessions: SessionStore? = nil
    ) {
        self.board = board
        self.tasksStore = tasks
        self.boardsStore = boards
        self.workspacesStore = workspaces
        self.sessionsStore = sessions
        self.columns = board.effectiveColumns
    }

    deinit {
        taskObservation.cancel()
        boardObservation.cancel()
        workspaceObservation.cancel()
        sessionObservation.cancel()
    }

    public func start() {
        taskObservation.start { [tasksStore, board] in
            Task {
                do {
                    for try await tasks in tasksStore.observeTasks(onBoard: board.id) {
                        self.tasks = tasks
                        self.recomputeColumns()
                        self.hasLoaded = true
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        boardObservation.start { [boardsStore, board] in
            Task {
                do {
                    for try await updated in boardsStore.observeBoard(id: board.id) {
                        guard let updated else {
                            self.isDeleted = true
                            continue
                        }
                        self.board = updated
                        self.recomputeColumns()
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }

        // Every session, not just this board's: the join would cost a query per card, and one
        // machine's session table is small. `talliesByTask` keys them so a card is a lookup.
        if let sessionsStore {
            sessionObservation.start {
                Task {
                    do {
                        for try await sessions in sessionsStore.observeAll() {
                            self.sessionTallies = SessionTally.talliesByTask(sessions)
                            self.sessionHighlights = SessionHighlight.byTask(sessions)
                        }
                    } catch {
                        self.lastError = String(describing: error)
                    }
                }
            }
        }

        workspaceObservation.start { [workspacesStore] in
            Task {
                do {
                    for try await workspaces in workspacesStore.observeAll() {
                        self.workspaces = workspaces
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }
    }

    public func stop() {
        taskObservation.cancel()
        boardObservation.cancel()
        workspaceObservation.cancel()
        sessionObservation.cancel()
    }

    /// The chips for one card. A task nothing has run on has none.
    public func tallies(forTask taskID: String) -> [SessionTally] {
        sessionTallies[taskID] ?? []
    }

    /// What one card's agent is doing. Nil for a task nothing has run on.
    public func highlight(forTask taskID: String) -> SessionHighlight? {
        sessionHighlights[taskID]
    }

    // MARK: - What the board is doing

    /// Every task on this board whose agent is stalled on a person, most recently stalled first.
    ///
    /// Scoped to this board's tasks on purpose: a banner on Sprint 24 that points at a card in
    /// Bugs sends the reader somewhere they cannot see.
    public var awaitingInput: [(task: TaskItem, highlight: SessionHighlight)] {
        tasks
            .compactMap { task in
                guard let highlight = sessionHighlights[task.id],
                      highlight.state == .waitingInput else { return nil }
                return (task, highlight)
            }
            .sorted { $0.highlight.since > $1.highlight.since }
    }

    /// How many of this board's cards are in each session state — the footer's tally.
    ///
    /// Counts *cards*, not sessions: the footer answers "how much of this board is in flight",
    /// and a task with four resumable sessions is still one card.
    public var cardsByState: [SessionState: Int] {
        var counts: [SessionState: Int] = [:]
        for task in tasks {
            guard let state = sessionHighlights[task.id]?.state else { continue }
            counts[state, default: 0] += 1
        }
        return counts
    }

    public func tasks(in column: BoardColumn) -> [TaskItem] {
        tasks.filter { column.contains(status: $0.status) }
    }

    public func count(in column: BoardColumn) -> Int {
        tasks(in: column).count
    }

    /// Columns the board actually defines, without the ones synthesised for orphan statuses.
    /// The editor works on these — a synthesised column is a symptom, not something to configure.
    public var configuredColumns: [BoardColumn] {
        board.effectiveColumns
    }

    /// Columns that exist only because a card is sitting in a status the board does not define.
    public var orphanColumns: [BoardColumn] {
        let configured = Set(configuredColumns.map(\.id))
        return columns.filter { !configured.contains($0.id) }
    }

    // MARK: - The board itself

    public func rename(to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEditSettings, !trimmed.isEmpty, trimmed != board.title else { return }
        var updated = board
        updated.title = trimmed
        await perform { try await boardsStore.update(updated) }
    }

    /// The board's rung of the working-directory chain (spec §5).
    public func setDefaultWorkspace(_ workspaceID: String?) async {
        guard canEditSettings, workspaceID != board.defaultWorkspaceId else { return }
        var updated = board
        updated.defaultWorkspaceId = workspaceID
        await perform { try await boardsStore.update(updated) }
    }

    /// The query a mirror syncs. Editing it is how a board's contents are changed at all, since
    /// the tasks themselves are Jira's.
    public func setJQL(_ jql: String) async {
        let trimmed = jql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isMirror, !trimmed.isEmpty, trimmed != board.jql else { return }
        var updated = board
        updated.jql = trimmed
        // The next sync has to be a full one: a different query means a different set of issues,
        // and an incremental run would only ever add to the old one.
        updated.lastSyncedAt = nil
        await perform { try await boardsStore.update(updated) }
    }

    public func setSyncInterval(_ seconds: Int) async {
        guard isMirror, seconds > 0, seconds != board.syncInterval else { return }
        var updated = board
        updated.syncInterval = seconds
        await perform { try await boardsStore.update(updated) }
    }

    /// Deletes the board. Its tasks survive — a board is a view onto them, never their owner.
    public func deleteBoard() async {
        await perform { try await boardsStore.delete(id: board.id) }
        isDeleted = true
    }

    /// How many tasks would be left without this board, for the confirmation prompt.
    public var taskCount: Int { tasks.count }

    // MARK: - What can be edited

    // Spec §9's read-only rule is about the *contents* of a mirror — its tasks come from Jira
    // and its columns are Jira's own. The board itself is still the user's: what it is called,
    // where its agents open, and what it syncs are all local decisions.

    /// Cards cannot be added, moved or edited on a mirror: Jira owns them.
    public var canEditCards: Bool { !board.isReadOnly }

    /// Columns on a mirror come from the Jira board and are replaced on every full sync, so
    /// editing them here would be undone without warning.
    public var canEditColumns: Bool { !board.isReadOnly }

    /// Name, default workspace, JQL and deletion are the user's, mirror or not.
    public var canEditSettings: Bool { true }

    /// Kept for the call sites that mean "can cards be edited".
    public var isEditable: Bool { canEditCards }

    /// Only a mirror has a query behind it.
    public var isMirror: Bool { board.isReadOnly }

    // MARK: - Cards

    @discardableResult
    public func addTask(title: String, to column: BoardColumn) async -> TaskItem? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEditable, !trimmed.isEmpty else { return nil }
        return await perform {
            try await tasksStore.create(title: trimmed, status: column.id, onBoard: board.id)
        }
    }

    public func move(_ task: TaskItem, to column: BoardColumn, at index: Int) async {
        guard isEditable else { return }
        await perform {
            try await tasksStore.move(
                taskID: task.id, toStatus: column.id, onBoard: board.id, index: index
            )
        }
    }

    public func update(_ task: TaskItem) async {
        guard isEditable else { return }
        await perform { try await tasksStore.update(task) }
    }

    public func delete(_ task: TaskItem) async {
        guard isEditable else { return }
        await perform { try await tasksStore.delete(id: task.id) }
    }

    /// Takes the task off this board without deleting it — it may live on others.
    public func removeFromBoard(_ task: TaskItem) async {
        await perform { try await tasksStore.removeFromBoard(taskID: task.id, boardID: board.id) }
    }

    // MARK: - Columns

    // Every one of these delegates the read-modify-write to the store, which does it inside a
    // transaction. Computing the new list here would read `board` as the observation last
    // delivered it, so two quick edits would each write their own version and one would be lost.

    @discardableResult
    public func addColumn(title: String) async -> BoardColumn? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEditColumns, !trimmed.isEmpty else { return nil }
        return await perform { try await boardsStore.addColumn(title: trimmed, on: board.id) } ?? nil
    }

    /// Renames a column without touching a single card: the id is what `task.status` holds, and
    /// it never changes, so renaming is purely cosmetic.
    public func renameColumn(_ column: BoardColumn, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEditColumns, !trimmed.isEmpty, trimmed != column.title else { return }
        await perform { try await boardsStore.renameColumn(column.id, to: trimmed, on: board.id) }
    }

    /// Reorders the columns. Cards keep their status, so nothing moves between columns.
    public func moveColumns(fromOffsets source: IndexSet, toOffset destination: Int) async {
        guard canEditColumns else { return }
        let ids = configuredColumns.moving(fromOffsets: source, toOffset: destination).map(\.id)
        await reorderColumns(ids: ids)
    }

    /// Reorders to exactly this sequence of ids. Unknown ids are ignored and columns the caller
    /// did not mention keep their relative order at the end.
    public func reorderColumns(ids: [String]) async {
        guard canEditColumns else { return }
        await perform { try await boardsStore.reorderColumns(ids: ids, on: board.id) }
    }

    /// True when the column can go without stranding any card — either it is empty, or there is
    /// somewhere else on this board to put its cards.
    public func canRemoveColumn(_ column: BoardColumn) -> Bool {
        guard canEditColumns, configuredColumns.contains(where: { $0.id == column.id }) else {
            return false
        }
        return configuredColumns.count > 1 || count(in: column) == 0
    }

    /// Removes a column, moving its cards to `destination` first.
    ///
    /// `destination` is required whenever the column holds cards: dropping it silently would
    /// leave them in a status nothing shows, and leaving them to be rescued by a synthesised
    /// column would quietly undo the deletion.
    public func removeColumn(_ column: BoardColumn, movingTasksTo destination: BoardColumn?) async {
        guard canEditColumns else { return }
        let cards = count(in: column)
        guard cards == 0 || destination != nil else {
            lastError = "\(cards) cards are in \u{201C}\(column.title)\u{201D}. Choose where to move them first."
            return
        }
        guard configuredColumns.count > 1 || cards == 0 else {
            lastError = "A board needs at least one column."
            return
        }

        await perform {
            try await boardsStore.removeColumn(
                column.id, movingTasksTo: destination?.id, on: board.id
            )
        }
    }

    /// Puts the board back on the default column set.
    public func resetColumnsToDefaults() async {
        guard canEditColumns else { return }
        _ = await setColumns(nil)
    }

    // MARK: - Internals

    @discardableResult
    private func setColumns(_ columns: [BoardColumn]?) async -> Bool {
        await perform { try await boardsStore.setColumns(columns, on: board.id) } != nil
    }


    private func recomputeColumns() {
        columns = board.effectiveColumns.includingColumns(forStatuses: tasks.map(\.status))
    }

    @discardableResult
    private func perform<T>(_ work: @MainActor () async throws -> T) async -> T? {
        do {
            let result = try await work()
            lastError = nil
            return result
        } catch {
            lastError = String(describing: error)
            return nil
        }
    }
}

extension Array {
    /// `move(fromOffsets:toOffset:)` without SwiftUI. Same semantics: `destination` is an index
    /// in the *original* array, so it is adjusted for the elements removed before it.
    func moving(fromOffsets source: IndexSet, toOffset destination: Int) -> [Element] {
        var result = self
        let lifted = source.sorted().map { result[$0] }
        for index in source.sorted(by: >) {
            result.remove(at: index)
        }
        let adjusted = destination - source.filter { $0 < destination }.count
        result.insert(contentsOf: lifted, at: Swift.min(Swift.max(adjusted, 0), result.count))
        return result
    }
}
