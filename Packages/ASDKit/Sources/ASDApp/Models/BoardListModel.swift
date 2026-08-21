import ASDData
import Foundation
import Observation

/// The sidebar's list of boards.
@Observable
@MainActor
public final class BoardListModel {
    public private(set) var boards: [Board] = []
    /// Last write that failed, for a non-modal banner. Cleared by the next successful write.
    public private(set) var lastError: String?
    public private(set) var hasLoaded = false

    private let store: BoardStore
    private nonisolated let observation = ObservationHandle()

    public init(store: BoardStore) {
        self.store = store
    }

    deinit {
        observation.cancel()
    }

    /// Begins observing. Safe to call more than once; only the first call starts anything.
    public func start() {
        observation.start { [store] in
            Task {
                do {
                    for try await boards in store.observeAll() {
                        self.boards = boards
                        self.hasLoaded = true
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }
    }

    public func stop() {
        observation.cancel()
    }

    /// Creates a bare board with the default columns and no workspace.
    ///
    /// The sidebar's "New Board" goes through `NewBoardModel` instead, which asks for the
    /// columns and the workspace up front; this stays as the plain one-argument path.
    ///
    /// Returns the new board so the caller can select it immediately.
    @discardableResult
    public func create(title: String) async -> Board? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return await perform { try await store.create(title: trimmed) }
    }

    public func rename(_ board: Board, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != board.title else { return }
        var updated = board
        updated.title = trimmed
        await perform { try await store.update(updated) }
    }

    public func setDefaultWorkspace(_ workspaceID: String?, on board: Board) async {
        var updated = board
        updated.defaultWorkspaceId = workspaceID
        await perform { try await store.update(updated) }
    }

    public func delete(_ board: Board) async {
        await perform { try await store.delete(id: board.id) }
    }

    public func reorder(ids: [String]) async {
        await perform { try await store.reorder(ids: ids) }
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
