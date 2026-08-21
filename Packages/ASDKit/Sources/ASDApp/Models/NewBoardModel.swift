import ASDCore
import ASDData
import Foundation
import Observation

/// The new-board wizard.
///
/// Creating a board used to be a one-field alert, which meant every board arrived with the same
/// three columns and no working directory, and both had to be found and fixed afterwards in a
/// screen the user had not seen yet. The wizard asks the three questions up front and writes the
/// board once, at the end — nothing is persisted until `create()`, so cancelling leaves no trace.
@Observable
@MainActor
public final class NewBoardModel {
    public enum Step: Int, CaseIterable, Comparable, Sendable {
        case name
        case columns
        case workspace

        public static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public private(set) var step: Step = .name

    /// Bound by the name field, so it is the one settable property here.
    public var title = ""
    public private(set) var preset: BoardPreset = .basic
    public private(set) var columns: [BoardColumn] = BoardPreset.basic.columns

    /// The board's default workspace. Nil means "follow the global default", which is a real
    /// answer and not an unfinished one (spec §5).
    public var defaultWorkspaceID: String?
    public private(set) var workspaces: [Workspace] = []
    public private(set) var globalDefaultWorkspaceID: String?

    public private(set) var isCreating = false
    public private(set) var lastError: String?

    /// Lowercased titles of the boards that already exist, for the duplicate-name hint.
    private var existingTitles: Set<String> = []

    private let boards: BoardStore
    private let workspacesStore: WorkspaceStore
    private let settings: AppSettingsStore

    public init(boards: BoardStore, workspaces: WorkspaceStore, settings: AppSettingsStore) {
        self.boards = boards
        self.workspacesStore = workspaces
        self.settings = settings
    }

    /// Reads the few things the wizard needs to describe the choices. A one-shot read rather than
    /// an observation: the sheet is short-lived, and a list that reshuffles under the cursor
    /// while someone is picking is worse than a list that is a second out of date.
    public func load() async {
        do {
            workspaces = try await workspacesStore.all()
            globalDefaultWorkspaceID = try await settings.defaultWorkspaceID()
            existingTitles = Set(try await boards.all().map { Self.fold($0.title) })
        } catch {
            lastError = String(describing: error)
        }
    }

    // MARK: - Navigation

    public var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A name is the only thing the wizard insists on; everything after it has a usable answer
    /// already filled in.
    public var canAdvance: Bool {
        step > .name || !trimmedTitle.isEmpty
    }

    public var canGoBack: Bool { step > .name }
    public var isLastStep: Bool { step == Step.allCases.last }

    public func advance() {
        guard canAdvance, let next = Step(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    public func goBack() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
    }

    /// Clicking a step in the header. Going back is always allowed; going forward needs whatever
    /// the steps in between were asking for.
    public func go(to target: Step) {
        guard target <= step || canAdvance else { return }
        step = target
    }

    /// Not an error — two boards may legitimately share a name — but worth saying, because the
    /// usual cause is having created this board already and forgotten.
    public var isTitleAlreadyUsed: Bool {
        let folded = Self.fold(trimmedTitle)
        return !folded.isEmpty && existingTitles.contains(folded)
    }

    // MARK: - Preset

    /// Replaces the columns wholesale, edits included. Choosing a preset is explicit, and a
    /// wizard showing "Delegation" as selected above somebody else's columns is worse than one
    /// that loses two renames.
    public func select(preset: BoardPreset) {
        self.preset = preset
        columns = preset.columns
    }

    // MARK: - Columns

    /// A board with no columns has nowhere to put a card, so the last one stays.
    public var canRemoveColumns: Bool { columns.count > 1 }

    public func addColumn(title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        columns.append(
            BoardColumn(id: BoardColumn.uniqueID(for: trimmed, among: columns), title: trimmed)
        )
    }

    /// The id is untouched, exactly as on a live board: it is what `task.status` holds.
    public func renameColumn(id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = columns.firstIndex(where: { $0.id == id }) else {
            return
        }
        columns[index].title = trimmed
    }

    public func removeColumn(id: String) {
        guard canRemoveColumns else { return }
        columns.removeAll { $0.id == id }
    }

    public func moveColumns(fromOffsets source: IndexSet, toOffset destination: Int) {
        columns = columns.moving(fromOffsets: source, toOffset: destination)
    }

    // MARK: - Creating

    /// Writes the board and returns it so the caller can select it. Returns nil when there is
    /// nothing to write or the write failed; `lastError` carries the reason.
    @discardableResult
    public func create() async -> Board? {
        // A click and a ⌘-Return can overlap, and two boards named the same is a confusing way
        // to find that out.
        guard !isCreating else { return nil }
        let name = trimmedTitle
        guard !name.isEmpty else { return nil }

        isCreating = true
        defer { isCreating = false }

        do {
            let board = try await boards.create(
                title: name,
                defaultWorkspaceId: defaultWorkspaceID,
                // Storing the defaults would pin this board to today's three columns. Leaving
                // them out is what lets `BoardColumn.defaults` still describe it tomorrow.
                columns: columns == BoardColumn.defaults ? nil : columns
            )
            lastError = nil
            return board
        } catch {
            lastError = String(describing: error)
            return nil
        }
    }

    private static func fold(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
