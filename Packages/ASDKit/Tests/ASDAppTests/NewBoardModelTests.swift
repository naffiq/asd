import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("New board wizard")
struct NewBoardModelTests {

    private struct Harness {
        let database: AppDatabase
        let boards: BoardStore
        let workspaces: WorkspaceStore
        let settings: AppSettingsStore
        let model: NewBoardModel

        @MainActor
        init() async throws {
            database = try AppDatabase.inMemory()
            boards = BoardStore(database: database)
            workspaces = WorkspaceStore(database: database)
            settings = AppSettingsStore(database: database)
            model = NewBoardModel(boards: boards, workspaces: workspaces, settings: settings)
        }

        @MainActor
        func stored(_ board: Board) async throws -> Board? {
            try await boards.board(id: board.id)
        }
    }

    // MARK: - Where it starts

    @Test("opens on the kind step, on a local board")
    func startsOnKind() async throws {
        let h = try await Harness()

        #expect(h.model.step == .kind)
        #expect(h.model.kind == .local)
        #expect(h.model.preset == .basic)
        #expect(h.model.columns == BoardColumn.defaults)
        #expect(h.model.title.isEmpty)
        #expect(h.model.canAdvance, "the kind is already answered by its default")
    }

    // MARK: - Kind

    @Test("a local board stays in this wizard")
    func localStaysHere() async throws {
        let h = try await Harness()

        h.model.advance()

        #expect(h.model.step == .name)
        #expect(!h.model.isHandedOffToJira)
    }

    // A mirror's steps are Jira's — a site, a token, a query, a preview — and none of them are
    // this wizard's. Past the kind step it stops asking and gets out of the way.
    @Test("a Jira mirror is handed off once the kind is settled")
    func jiraHandsOff() async throws {
        let h = try await Harness()

        h.model.select(kind: .jiraMirror)
        #expect(!h.model.isHandedOffToJira, "the kind step is still this wizard's")

        h.model.advance()
        #expect(h.model.isHandedOffToJira)
    }

    @Test("going back from the handoff returns to the kind step")
    func backOutOfHandoff() async throws {
        let h = try await Harness()
        h.model.select(kind: .jiraMirror)
        h.model.advance()

        h.model.goBack()

        #expect(h.model.step == .kind)
        #expect(!h.model.isHandedOffToJira)
    }

    @Test("switching back to local keeps the local answers")
    func switchingBackKeepsAnswers() async throws {
        let h = try await Harness()
        h.model.title = "Work"
        h.model.select(preset: .delegation)

        h.model.select(kind: .jiraMirror)
        h.model.select(kind: .local)

        #expect(h.model.title == "Work")
        #expect(h.model.columns == BoardPreset.delegation.columns)
    }

    // The mirror's board is created by the Jira wizard, from its query. Creating an empty local
    // one here as well would leave a stray board behind every time.
    @Test("a mirror is never created by this wizard")
    func mirrorIsNotCreatedHere() async throws {
        let h = try await Harness()
        h.model.title = "Work"
        h.model.select(kind: .jiraMirror)

        #expect(await h.model.create() == nil)
        #expect(try await h.boards.all().isEmpty)
    }

    @Test("loads the workspaces to choose from without preselecting one")
    func loadsWorkspaces() async throws {
        let h = try await Harness()
        let workspace = try await h.workspaces.create(
            Workspace(name: "Repo", repoPath: "/tmp/repo")
        )
        try await h.settings.setDefaultWorkspaceID(workspace.id)

        await h.model.load()

        #expect(h.model.workspaces.map(\.id) == [workspace.id])
        #expect(h.model.globalDefaultWorkspaceID == workspace.id)
        // Deliberately left nil rather than pinned to the current global default: a board that
        // stores no workspace follows the global one, and copying the id here would freeze it.
        #expect(h.model.defaultWorkspaceID == nil)
    }

    // MARK: - Navigation

    @Test("a blank name holds the wizard on the name step", arguments: ["", "   ", "\n\t"])
    func blankNameBlocks(name: String) async throws {
        let h = try await Harness()
        h.model.advance()
        h.model.title = name

        #expect(!h.model.canAdvance)
        h.model.advance()
        #expect(h.model.step == .name)
    }

    @Test("stepping forward and back keeps what was entered")
    func backKeepsEntries() async throws {
        let h = try await Harness()
        h.model.advance()
        h.model.title = "Work"

        h.model.advance()
        #expect(h.model.step == .columns)
        h.model.addColumn(title: "Blocked")

        h.model.advance()
        #expect(h.model.step == .workspace)
        #expect(h.model.isLastStep)

        h.model.goBack()
        h.model.goBack()
        #expect(h.model.step == .name)
        #expect(h.model.title == "Work")
        #expect(h.model.columns.map(\.title).contains("Blocked"))
    }

    @Test("the first step has nowhere to go back to")
    func firstStepHasNoBack() async throws {
        let h = try await Harness()

        #expect(!h.model.canGoBack)
        h.model.goBack()
        #expect(h.model.step == .kind)
    }

    // Jumping ahead has to clear every step in between, not just the one being left — from the
    // kind step, which is always satisfied, the name step is still in the way.
    @Test("a later step cannot be jumped to until the board has a name")
    func jumpNeedsName() async throws {
        let h = try await Harness()

        h.model.go(to: .workspace)
        #expect(h.model.step == .kind)

        h.model.go(to: .name)
        #expect(h.model.step == .name)

        h.model.go(to: .workspace)
        #expect(h.model.step == .name, "still nameless")

        h.model.title = "Work"
        h.model.go(to: .workspace)
        #expect(h.model.step == .workspace)
    }

    // MARK: - Presets

    @Test("choosing a preset replaces the columns")
    func presetReplacesColumns() async throws {
        let h = try await Harness()

        h.model.select(preset: .delegation)

        #expect(h.model.preset == .delegation)
        #expect(h.model.columns == BoardPreset.delegation.columns)
    }

    // Switching preset is an explicit act, so it wins over edits — the alternative is a wizard
    // that shows "Delegation" selected while displaying somebody else's columns.
    @Test("switching preset discards column edits")
    func presetDiscardsEdits() async throws {
        let h = try await Harness()
        h.model.addColumn(title: "Blocked")

        h.model.select(preset: .blank)

        #expect(h.model.columns == BoardPreset.blank.columns)
    }

    @Test("re-choosing the current preset restores its columns")
    func reselectingResets() async throws {
        let h = try await Harness()
        h.model.removeColumn(id: "done")

        h.model.select(preset: .basic)

        #expect(h.model.columns == BoardColumn.defaults)
    }

    // MARK: - Columns

    @Test("adding a column keeps ids unique")
    func addKeepsIDsUnique() async throws {
        let h = try await Harness()

        h.model.addColumn(title: "Blocked")
        h.model.addColumn(title: "Blocked")

        let ids = h.model.columns.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(h.model.columns.filter { $0.title == "Blocked" }.count == 2)
    }

    @Test("a blank column title adds nothing", arguments: ["", "   "])
    func blankColumnIgnored(title: String) async throws {
        let h = try await Harness()

        h.model.addColumn(title: title)

        #expect(h.model.columns == BoardColumn.defaults)
    }

    @Test("renaming a column leaves its id alone")
    func renameKeepsID() async throws {
        let h = try await Harness()

        h.model.renameColumn(id: "doing", to: "Working")

        #expect(h.model.columns.first { $0.id == "doing" }?.title == "Working")
    }

    @Test("a rename to nothing is ignored")
    func blankRenameIgnored() async throws {
        let h = try await Harness()

        h.model.renameColumn(id: "doing", to: "  ")

        #expect(h.model.columns == BoardColumn.defaults)
    }

    @Test("the last column cannot be removed")
    func lastColumnStays() async throws {
        let h = try await Harness()
        h.model.select(preset: .blank)

        #expect(!h.model.canRemoveColumns)
        h.model.removeColumn(id: "todo")

        #expect(h.model.columns == BoardPreset.blank.columns)
    }

    @Test("columns can be reordered")
    func reorder() async throws {
        let h = try await Harness()

        h.model.moveColumns(fromOffsets: IndexSet(integer: 2), toOffset: 0)

        #expect(h.model.columns.map(\.id) == ["done", "todo", "doing"])
    }

    // MARK: - Duplicate names

    @Test("an existing board with the same name is pointed out, but does not block")
    func duplicateNameWarns() async throws {
        let h = try await Harness()
        _ = try await h.boards.create(title: "Work")
        await h.model.load()

        h.model.title = "  work "

        #expect(h.model.isTitleAlreadyUsed, "matching is trimmed and case-insensitive")
        #expect(h.model.canAdvance, "two boards may legitimately share a name")
    }

    @Test("a fresh name is not flagged")
    func freshNameIsFine() async throws {
        let h = try await Harness()
        _ = try await h.boards.create(title: "Work")
        await h.model.load()

        h.model.title = "Personal"

        #expect(!h.model.isTitleAlreadyUsed)
    }

    // MARK: - Creating

    @Test("creating writes the title, the columns and the default workspace")
    func createWritesEverything() async throws {
        let h = try await Harness()
        let workspace = try await h.workspaces.create(
            Workspace(name: "Repo", repoPath: "/tmp/repo")
        )
        await h.model.load()

        h.model.title = "  Work  "
        h.model.select(preset: .delegation)
        h.model.addColumn(title: "Blocked")
        h.model.defaultWorkspaceID = workspace.id

        let board = try #require(await h.model.create())
        let stored = try #require(try await h.stored(board))

        #expect(stored.title == "Work")
        #expect(stored.kind == .local)
        #expect(stored.defaultWorkspaceId == workspace.id)
        #expect(stored.columns?.map(\.title) == ["Backlog", "Ready for Agent", "Agent Working",
                                                 "Review", "Done", "Blocked"])
    }

    // Storing the defaults would pin the board to today's three columns; leaving them out is what
    // lets `BoardColumn.defaults` still describe it tomorrow.
    @Test("a board left on the basic preset stores no columns at all")
    func basicStoresNothing() async throws {
        let h = try await Harness()
        h.model.title = "Work"

        let board = try #require(await h.model.create())

        #expect(try await h.stored(board)?.columns == nil)
    }

    @Test("editing the basic preset does store the columns")
    func editedBasicStoresColumns() async throws {
        let h = try await Harness()
        h.model.title = "Work"
        h.model.renameColumn(id: "doing", to: "Working")

        let board = try #require(await h.model.create())

        #expect(try await h.stored(board)?.columns?.map(\.title) == ["To Do", "Working", "Done"])
    }

    @Test("creating without a name writes nothing", arguments: ["", "   "])
    func createNeedsName(title: String) async throws {
        let h = try await Harness()
        h.model.title = title

        #expect(await h.model.create() == nil)
        #expect(try await h.boards.all().isEmpty)
    }

    @Test("new boards land at the end of the sidebar")
    func createAppends() async throws {
        let h = try await Harness()
        _ = try await h.boards.create(title: "First")

        h.model.title = "Second"
        _ = await h.model.create()

        #expect(try await h.boards.all().map(\.title) == ["First", "Second"])
    }

    // Two clicks on Create used to be two boards. The button disables itself, but a keyboard
    // shortcut and a click can still overlap.
    @Test("creating twice makes one board")
    func createIsIdempotent() async throws {
        let h = try await Harness()
        h.model.title = "Work"

        async let first = h.model.create()
        async let second = h.model.create()
        let made = [await first, await second].compactMap { $0 }

        #expect(made.count == 1)
        #expect(try await h.boards.all().count == 1)
    }
}
