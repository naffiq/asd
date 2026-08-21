import ASDData
import Foundation
import Observation

/// Which project the window is looking at.
///
/// There is always one. The whole app is drawn inside a project — boards, notes and terminals all
/// come from it — so "no project" is not a state the UI can render anything useful in. When the
/// database has none, this makes one; when nothing is remembered, it picks the first.
///
/// The choice survives a relaunch: coming back to the wrong project would mean re-picking it
/// every single morning.
@Observable
@MainActor
public final class ProjectScopeModel {
    /// Every project, with the counts the switcher shows.
    public private(set) var summaries: [ProjectSummary] = []
    public private(set) var selectedProjectID: String?
    /// True once a project is in view. The window shows nothing until then — which is a blink,
    /// not a screen.
    public private(set) var hasLoaded = false
    public private(set) var lastError: String?
    /// Set when boards that belonged to no project were gathered into this one, so the UI can
    /// say so instead of silently rearranging the sidebar.
    public private(set) var adoptedBoardCount = 0

    private let store: ProjectStore
    private let settings: AppSettingsStore
    private nonisolated let observation = ObservationHandle()

    /// What the first project is called when the app makes one.
    public static let defaultProjectTitle = "My Project"

    public init(store: ProjectStore, settings: AppSettingsStore) {
        self.store = store
        self.settings = settings
    }

    deinit {
        observation.cancel()
    }

    public var projects: [Project] { summaries.map(\.project) }

    public var current: Project? {
        guard let selectedProjectID else { return nil }
        return summaries.first { $0.id == selectedProjectID }?.project
    }

    public var currentSummary: ProjectSummary? {
        guard let selectedProjectID else { return nil }
        return summaries.first { $0.id == selectedProjectID }
    }

    public func start() {
        observation.start { [store, settings] in
            Task {
                // Read the remembered choice before the first list arrives: applying it later
                // would move the selection out from under a click made in between.
                let remembered = try? await settings.selectedProjectID()

                do {
                    for try await summaries in store.observeSummaries() {
                        self.summaries = summaries
                        await self.settle(remembered: remembered)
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

    public func select(_ projectID: String) async {
        guard projectID != selectedProjectID, summaries.contains(where: { $0.id == projectID })
        else { return }
        selectedProjectID = projectID
        adoptedBoardCount = 0
        await perform { try await settings.setSelectedProjectID(projectID) }
    }

    /// Creates a project and moves the window into it — creating one and staying outside it is
    /// never what was meant.
    @discardableResult
    public func create(title: String) async -> Project? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let project = await perform({ try await store.create(title: trimmed) }) else {
            return nil
        }
        selectedProjectID = project.id
        await perform { try await settings.setSelectedProjectID(project.id) }
        return project
    }

    public func acknowledgeAdoptedBoards() {
        adoptedBoardCount = 0
    }

    // MARK: - Internals

    /// Makes the two invariants true after every change to the list: a project exists, and one
    /// of them is selected.
    private func settle(remembered: String?) async {
        guard !summaries.isEmpty else {
            // The last project was just deleted, or this is a brand new database.
            _ = await perform { try await store.create(title: Self.defaultProjectTitle) }
            return  // The observation delivers the new list, and this runs again with it.
        }

        let known = Set(summaries.map(\.id))
        if let id = selectedProjectID, known.contains(id) {
            hasLoaded = true
            return
        }

        // A remembered project that has since been deleted falls back to the first one rather
        // than leaving the window pointing at nothing.
        let chosen = remembered.flatMap { known.contains($0) ? $0 : nil } ?? summaries[0].id
        selectedProjectID = chosen
        await perform { try await settings.setSelectedProjectID(chosen) }
        await adoptOrphans(into: chosen)
        hasLoaded = true
    }

    /// Boards belonging to no project are invisible now that the window is always scoped. This
    /// is where they are rescued: at launch, and again after a project is deleted.
    private func adoptOrphans(into projectID: String) async {
        let adopted = await perform { try await store.adoptOrphanBoards(into: projectID) } ?? []
        if !adopted.isEmpty { adoptedBoardCount = adopted.count }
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
