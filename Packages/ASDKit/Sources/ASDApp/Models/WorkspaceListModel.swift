import ASDCore
import ASDData
import Foundation
import Observation

/// Workspaces: the repositories and folders agents can be opened in.
@Observable
@MainActor
public final class WorkspaceListModel {
    public private(set) var workspaces: [Workspace] = []
    public private(set) var defaultWorkspaceID: String?
    public private(set) var lastError: String?
    public private(set) var hasLoaded = false

    /// What the probe found about the folder the user just picked, awaiting confirmation.
    public private(set) var pendingFolder: RepositoryInfo?
    public private(set) var isInspecting = false

    private let store: WorkspaceStore
    private let settings: AppSettingsStore
    private let probe: RepositoryProbe
    private nonisolated let observation = ObservationHandle()

    public init(store: WorkspaceStore, settings: AppSettingsStore, probe: RepositoryProbe) {
        self.store = store
        self.settings = settings
        self.probe = probe
    }

    deinit {
        observation.cancel()
    }

    public func start() {
        observation.start { [store] in
            Task {
                do {
                    for try await workspaces in store.observeAll() {
                        self.workspaces = workspaces
                        self.hasLoaded = true
                    }
                } catch {
                    self.lastError = String(describing: error)
                }
            }
        }
        Task { defaultWorkspaceID = try? await settings.defaultWorkspaceID() }
    }

    public func stop() {
        observation.cancel()
    }

    // MARK: - Adding

    /// Inspects a folder the user picked. The result is held for confirmation rather than saved
    /// straight away — spec §5 wants the resolved path visible and editable, never a surprise.
    public func inspect(folder path: String) async {
        isInspecting = true
        defer { isInspecting = false }
        pendingFolder = await probe.inspect(path: path)
    }

    public func cancelPendingFolder() {
        pendingFolder = nil
    }

    /// Saves the inspected folder as a workspace, taking the probe's findings as defaults.
    @discardableResult
    public func confirmPendingFolder(
        name: String? = nil,
        useRepositoryRoot: Bool = true,
        useWorktree: Bool? = nil,
        setupCommand: String? = nil
    ) async -> Workspace? {
        guard let info = pendingFolder else { return nil }

        let path = useRepositoryRoot ? (info.repositoryRoot ?? info.path) : info.path
        let trimmedName = (name ?? info.suggestedName).trimmingCharacters(in: .whitespacesAndNewlines)

        let workspace = Workspace(
            name: trimmedName.isEmpty ? info.suggestedName : trimmedName,
            repoPath: path,
            isGit: info.isGitRepository,
            // A plain folder has nowhere to put a worktree, so it always works in place.
            useWorktree: info.isGitRepository ? (useWorktree ?? true) : false,
            defaultBranch: info.defaultBranch ?? "main",
            worktreeRoot: info.isGitRepository ? info.suggestedWorktreeRoot : nil,
            setupCommand: setupCommand?.isEmpty == true ? nil : setupCommand
        )

        let saved = await perform { try await store.create(workspace) }
        if saved != nil { pendingFolder = nil }

        // The first workspace becomes the global default: without one, the last rung of the
        // working-directory chain is empty and every launch has to ask.
        if saved != nil, defaultWorkspaceID == nil {
            await setDefault(workspace.id)
        }
        return saved
    }

    // MARK: - Editing

    public func update(_ workspace: Workspace) async {
        await perform { try await store.update(workspace) }
    }

    public func delete(_ workspace: Workspace) async {
        await perform { try await store.delete(id: workspace.id) }
        if defaultWorkspaceID == workspace.id {
            defaultWorkspaceID = nil
        }
    }

    public func setDefault(_ workspaceID: String?) async {
        await perform { try await settings.setDefaultWorkspaceID(workspaceID) }
        defaultWorkspaceID = workspaceID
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
