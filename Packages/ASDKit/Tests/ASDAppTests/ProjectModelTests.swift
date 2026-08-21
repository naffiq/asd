import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("ProjectScopeModel")
struct ProjectScopeModelTests {

    private func makeModel() throws -> (ProjectScopeModel, ProjectStore, AppSettingsStore, AppDatabase) {
        let db = try AppDatabase.inMemory()
        let projects = ProjectStore(database: db)
        let settings = AppSettingsStore(database: db)
        return (ProjectScopeModel(store: projects, settings: settings), projects, settings, db)
    }

    // The whole window is drawn inside a project, so an empty database has no state it could
    // render. It gets one rather than an empty screen with a "create a project" plea.
    @Test("an empty database gets a project of its own")
    func createsTheFirstProject() async throws {
        let (model, projects, _, _) = try makeModel()

        model.start()

        #expect(await waitFor { model.current != nil })
        #expect(model.current?.title == ProjectScopeModel.defaultProjectTitle)
        #expect(try await projects.all().count == 1)
    }

    @Test("with projects but nothing remembered, the first one is picked")
    func picksTheFirstProject() async throws {
        let (model, projects, _, _) = try makeModel()
        _ = try await projects.create(title: "Tracker")
        _ = try await projects.create(title: "Website")

        model.start()

        // One combined condition: waiting for the selection and *then* asserting on hasLoaded
        // passes or fails depending on where the settle happens to be.
        #expect(await waitFor { model.hasLoaded && model.current?.title == "Tracker" })
    }

    @Test("picking a project scopes the window to it")
    func selectScopes() async throws {
        let (model, projects, _, _) = try makeModel()
        _ = try await projects.create(title: "Tracker")
        let second = try await projects.create(title: "Website")
        model.start()
        _ = await waitFor { model.hasLoaded }

        await model.select(second.id)

        #expect(model.current?.title == "Website")
    }

    @Test("the choice survives a relaunch")
    func selectionIsRemembered() async throws {
        let (model, projects, settings, _) = try makeModel()
        _ = try await projects.create(title: "Tracker")
        let second = try await projects.create(title: "Website")
        model.start()
        _ = await waitFor { model.hasLoaded }
        await model.select(second.id)

        let relaunched = ProjectScopeModel(store: projects, settings: settings)
        relaunched.start()

        #expect(await waitFor { relaunched.current?.id == second.id })
    }

    @Test("a remembered project that no longer exists falls back to the first one")
    func staleRememberedSelectionFallsBack() async throws {
        let (model, projects, settings, _) = try makeModel()
        try await settings.setSelectedProjectID("gone")
        _ = try await projects.create(title: "Tracker")

        model.start()

        #expect(await waitFor { model.current?.title == "Tracker" })
    }

    // Deleting the project you are in must not leave the window with nothing to draw.
    @Test("deleting the last project immediately yields a new one")
    func deletingTheLastProjectMakesAnother() async throws {
        let (model, projects, _, _) = try makeModel()
        let only = try await projects.create(title: "Tracker")
        model.start()
        _ = await waitFor { model.hasLoaded }

        try await projects.delete(id: only.id)

        #expect(await waitFor {
            model.current != nil && model.current?.id != only.id
        })
        #expect(model.current?.title == ProjectScopeModel.defaultProjectTitle)
    }

    @Test("deleting the project in view moves to one that is left")
    func deletingSelectedProjectMovesOn() async throws {
        let (model, projects, _, _) = try makeModel()
        let first = try await projects.create(title: "Tracker")
        _ = try await projects.create(title: "Website")
        model.start()
        _ = await waitFor { model.current?.id == first.id }

        try await projects.delete(id: first.id)

        #expect(await waitFor { model.current?.title == "Website" })
    }

    // Boards from before projects existed, and boards left behind by a deleted project, would
    // otherwise be reachable from nowhere.
    @Test("boards belonging to no project are gathered into the one in view")
    func adoptsUnfiledBoards() async throws {
        let (model, projects, _, db) = try makeModel()
        let boards = BoardStore(database: db)
        _ = try await boards.create(title: "Legacy")
        let project = try await projects.create(title: "Tracker")

        model.start()

        #expect(await waitFor { model.adoptedBoardCount == 1 })
        #expect(try await projects.boards(inProject: project.id).map(\.title) == ["Legacy"])
    }

    @Test("a board already in some project is not moved")
    func doesNotStealFiledBoards() async throws {
        let (model, projects, settings, db) = try makeModel()
        let boards = BoardStore(database: db)
        let home = try await projects.create(title: "Tracker")
        let other = try await projects.create(title: "Website")
        let board = try await boards.create(title: "Filed")
        try await projects.addBoard(board.id, to: other.id)
        try await settings.setSelectedProjectID(home.id)

        model.start()

        #expect(await waitFor { model.hasLoaded })
        #expect(try await projects.boards(inProject: home.id).isEmpty)
        #expect(model.adoptedBoardCount == 0)
    }

    @Test("a new project is created and moved into in one step")
    func createSelects() async throws {
        let (model, _, _, _) = try makeModel()
        model.start()
        _ = await waitFor { model.hasLoaded }

        let project = try #require(await model.create(title: "Tracker"))

        #expect(model.selectedProjectID == project.id)
        #expect(model.current?.title == "Tracker")
    }

    @Test("a blank title creates nothing", arguments: ["", "   ", "\n"])
    func blankTitleIsRejected(title: String) async throws {
        let (model, projects, _, _) = try makeModel()
        _ = try await projects.create(title: "Tracker")
        model.start()
        _ = await waitFor { model.hasLoaded }

        #expect(await model.create(title: title) == nil)
        #expect(try await projects.all().count == 1)
    }

    @Test("the switcher gets each project's counts")
    func summariesReachTheSwitcher() async throws {
        let (model, projects, _, db) = try makeModel()
        let boards = BoardStore(database: db)
        let project = try await projects.create(title: "Tracker")
        let board = try await boards.create(title: "A")
        try await projects.addBoard(board.id, to: project.id)

        model.start()

        #expect(await waitFor { model.currentSummary?.boardCount == 1 })
    }
}

@MainActor
@Suite("ProjectModel")
struct ProjectModelTests {

    private struct Harness {
        let model: ProjectModel
        let projects: ProjectStore
        let notes: NoteStore
        let boards: BoardStore
        let project: Project
        let database: AppDatabase
    }

    /// `bodySaveDelay: .zero` keeps the debounce out of the way: tests that care about it set
    /// their own, everything else writes as soon as it is flushed.
    private func makeHarness(bodySaveDelay: Duration = .zero) async throws -> Harness {
        let db = try AppDatabase.inMemory()
        let projects = ProjectStore(database: db)
        let notes = NoteStore(database: db)
        let boards = BoardStore(database: db)
        let project = try await projects.create(title: "Tracker")
        let model = ProjectModel(
            project: project,
            projects: projects,
            notes: notes,
            boards: boards,
            bodySaveDelay: bodySaveDelay
        )
        model.start()
        _ = await waitFor { model.hasLoaded }
        return Harness(
            model: model,
            projects: projects,
            notes: notes,
            boards: boards,
            project: project,
            database: db
        )
    }

    // MARK: - Boards

    @Test("adding a board puts it in the project and takes it out of the picker")
    func addingBoardMovesItOutOfThePicker() async throws {
        let h = try await makeHarness()
        let board = try await h.boards.create(title: "Backend")
        #expect(await waitFor { h.model.boardsAvailableToAdd.map(\.title) == ["Backend"] })

        await h.model.addBoard(board)

        #expect(await waitFor {
            h.model.boards.map(\.title) == ["Backend"] && h.model.boardsAvailableToAdd.isEmpty
        })
    }

    @Test("a project gathers several boards, in the order they were added")
    func gathersSeveralBoards() async throws {
        let h = try await makeHarness()
        let first = try await h.boards.create(title: "Backend")
        let second = try await h.boards.create(title: "Design")

        await h.model.addBoard(second)
        await h.model.addBoard(first)

        #expect(await waitFor { h.model.boards.map(\.title) == ["Design", "Backend"] })
    }

    // A project gathers boards; it never owns them. Removing one has to be as cheap and as
    // reversible as it sounds, which is why nothing here asks for confirmation.
    @Test("removing a board from the project leaves the board itself alone")
    func removingBoardKeepsIt() async throws {
        let h = try await makeHarness()
        let elsewhere = try await h.projects.create(title: "Website")
        let board = try await h.boards.create(title: "Backend")
        await h.model.addBoard(board)
        try await h.projects.addBoard(board.id, to: elsewhere.id)
        #expect(await waitFor { h.model.canRemoveBoard(board) })

        await h.model.removeBoard(board)

        #expect(await waitFor { h.model.boards.isEmpty })
        #expect(try await h.boards.board(id: board.id) != nil)
    }

    // The sidebar always shows one project, so a board in none would be gone from the app while
    // still sitting in the database.
    @Test("a board in no other project cannot be removed, and the message says what to do")
    func removingTheOnlyMembershipIsRefused() async throws {
        let h = try await makeHarness()
        let board = try #require(await h.model.createBoard(title: "Backend"))
        #expect(await waitFor { h.model.boards.count == 1 })

        #expect(!h.model.canRemoveBoard(board))
        await h.model.removeBoard(board)

        #expect(h.model.boards.map(\.id) == [board.id])
        #expect(h.model.lastError?.contains("only in this project") == true)
    }

    @Test("the delete prompt says boards survive and notes do not")
    func deleteExplanationIsHonest() async throws {
        let h = try await makeHarness()
        let board = try await h.boards.create(title: "Backend")
        await h.model.addBoard(board)
        await h.model.addNote(title: "Spec")
        #expect(await waitFor { h.model.boards.count == 1 && h.model.notes.count == 1 })

        let explanation = h.model.deleteExplanation

        #expect(explanation.contains("1 board is not deleted"))
        #expect(explanation.contains("1 note will be deleted"))
    }

    @Test("removing a board narrows what the terminals section shows")
    func membershipIsObserved() async throws {
        let h = try await makeHarness()
        let board = try #require(await h.model.createBoard(title: "Backend"))
        #expect(await waitFor { h.model.boardMembership[board.id] == 1 })

        let elsewhere = try await h.projects.create(title: "Website")
        try await h.projects.addBoard(board.id, to: elsewhere.id)

        #expect(await waitFor { h.model.boardMembership[board.id] == 2 })
    }

    @Test("deleting the project keeps its boards")
    func deletingProjectKeepsBoards() async throws {
        let h = try await makeHarness()
        let board = try await h.boards.create(title: "Backend")
        await h.model.addBoard(board)
        #expect(await waitFor { h.model.boards.count == 1 })

        await h.model.deleteProject()

        #expect(h.model.isDeleted)
        #expect(try await h.boards.all().map(\.title) == ["Backend"])
    }

    @Test("creating a board from inside a project gathers it there")
    func createBoardGathersIt() async throws {
        let h = try await makeHarness()

        let board = try #require(await h.model.createBoard(title: "Backend"))

        #expect(await waitFor { h.model.boards.map(\.id) == [board.id] })
        #expect(try await h.boards.board(id: board.id)?.title == "Backend")
    }

    // MARK: - Terminals

    @Test("a session on a task on one of the project's boards belongs to the project")
    func terminalsFollowTheBoards() async throws {
        let h = try await makeHarness()
        let tasks = TaskStore(database: h.database)
        let board = try #require(await h.model.createBoard(title: "Backend"))
        let task = try await tasks.create(title: "Ship it", onBoard: board.id)
        #expect(await waitFor { h.model.taskIDs == [task.id] })

        let split = h.model.splitTerminals([Session(taskId: task.id)])

        #expect(split.here.count == 1)
        #expect(split.elsewhere.isEmpty)
    }

    // A terminal disappearing from the sidebar reads exactly like the agent having died. It has
    // to stay visible somewhere, whatever project the window is looking at.
    @Test("a terminal from elsewhere is set aside, never dropped")
    func foreignTerminalsAreKeptVisible() async throws {
        let h = try await makeHarness()
        let outside = Session(taskId: "task-in-another-project")
        let adopted = Session(taskId: nil)

        let split = h.model.splitTerminals([outside, adopted])

        #expect(split.here.isEmpty)
        #expect(split.elsewhere.map(\.id) == [outside.id, adopted.id])
    }

    @Test("taking a board out of the project takes its terminals with it")
    func removingBoardNarrowsTheTerminals() async throws {
        let h = try await makeHarness()
        let tasks = TaskStore(database: h.database)
        let elsewhere = try await h.projects.create(title: "Website")
        let board = try #require(await h.model.createBoard(title: "Backend"))
        try await h.projects.addBoard(board.id, to: elsewhere.id)
        let task = try await tasks.create(title: "Ship it", onBoard: board.id)
        #expect(await waitFor { h.model.taskIDs == [task.id] && h.model.canRemoveBoard(board) })

        await h.model.removeBoard(board)

        #expect(await waitFor { h.model.taskIDs.isEmpty })
        #expect(h.model.splitTerminals([Session(taskId: task.id)]).elsewhere.count == 1)
    }

    // MARK: - Notes

    @Test("a note added at the top level shows up in the tree and is selected")
    func addNoteSelectsIt() async throws {
        let h = try await makeHarness()

        let note = try #require(await h.model.addNote(title: "Spec"))

        #expect(h.model.selectedNoteID == note.id)
        #expect(await waitFor { h.model.noteTree.map(\.item.title) == ["Spec"] })
    }

    @Test("a note added under another nests inside it")
    func addNoteNests() async throws {
        let h = try await makeHarness()
        let parent = try #require(await h.model.addNote(title: "Spec"))

        _ = await h.model.addNote(title: "§4 Data model", under: parent.id)

        #expect(await waitFor {
            h.model.noteTree.first?.children.map(\.item.title) == ["§4 Data model"]
        })
    }

    @Test("nesting goes as deep as the user wants")
    func nestsDeeply() async throws {
        let h = try await makeHarness()
        var parentID: String?
        for level in 0..<4 {
            parentID = await h.model.addNote(title: "L\(level)", under: parentID)?.id
        }

        #expect(await waitFor {
            h.model.noteTree.flatMap(\.flattened).map(\.depth) == [0, 1, 2, 3]
        })
    }

    @Test("the body is written once typing stops")
    func bodyIsSavedAfterTheDebounce() async throws {
        let h = try await makeHarness(bodySaveDelay: .milliseconds(10))
        let note = try #require(await h.model.addNote(title: "Spec"))

        h.model.editBody("first draft", for: note.id)

        #expect(await waitFor { h.model.notes.first?.body == "first draft" })
    }

    // The last keystrokes before a click land in `pendingBody`. Switching notes without writing
    // them out would drop them silently.
    @Test("selecting another note writes out what was being typed in this one")
    func selectingAnotherNoteFlushesTheBody() async throws {
        let h = try await makeHarness(bodySaveDelay: .seconds(30))
        let first = try #require(await h.model.addNote(title: "Spec"))
        let second = try #require(await h.model.addNote(title: "Decisions"))

        h.model.editBody("unsaved", for: first.id)
        await h.model.select(noteID: second.id)

        #expect(await waitFor { h.model.notes.first { $0.id == first.id }?.body == "unsaved" })
        #expect(h.model.selectedNoteID == second.id)
    }

    @Test("the editor shows what is being typed, not the last thing written")
    func bodyReadsBackWhatIsBeingTyped() async throws {
        let h = try await makeHarness(bodySaveDelay: .seconds(30))
        let note = try #require(await h.model.addNote(title: "Spec"))

        h.model.editBody("in flight", for: note.id)

        #expect(h.model.body(of: note) == "in flight")
    }

    @Test("the prompt knows how many notes a delete takes with it")
    func descendantCountFeedsThePrompt() async throws {
        let h = try await makeHarness()
        let root = try #require(await h.model.addNote(title: "Spec"))
        let child = try #require(await h.model.addNote(title: "§4", under: root.id))
        _ = await h.model.addNote(title: "§4.1", under: child.id)
        #expect(await waitFor { h.model.notes.count == 3 })

        #expect(h.model.descendantCount(of: root.id) == 2)
        #expect(h.model.descendantCount(of: child.id) == 1)
    }

    @Test("deleting a note takes its branch and clears a selection that went with it")
    func deleteTakesTheBranch() async throws {
        let h = try await makeHarness()
        let root = try #require(await h.model.addNote(title: "Spec"))
        let child = try #require(await h.model.addNote(title: "§4", under: root.id))
        #expect(await waitFor { h.model.notes.count == 2 })
        await h.model.select(noteID: child.id)

        await h.model.deleteNote(root.id)

        // One condition, not two in sequence: waiting for the notes to go and *then* asserting
        // on the selection passes whenever the observation lands between the two.
        #expect(await waitFor { h.model.notes.isEmpty && h.model.selectedNoteID == nil })
    }

    @Test("deleting a note elsewhere in the tree leaves the selection alone")
    func deleteKeepsUnrelatedSelection() async throws {
        let h = try await makeHarness()
        let kept = try #require(await h.model.addNote(title: "Decisions"))
        let doomed = try #require(await h.model.addNote(title: "Scratch"))
        #expect(await waitFor { h.model.notes.count == 2 })
        await h.model.select(noteID: kept.id)

        await h.model.deleteNote(doomed.id)

        #expect(await waitFor { h.model.notes.count == 1 })
        #expect(h.model.selectedNoteID == kept.id)
    }

    @Test("a note deleted from elsewhere does not leave the editor on a ghost")
    func selectionIsPrunedWhenTheNoteDisappears() async throws {
        let h = try await makeHarness()
        let note = try #require(await h.model.addNote(title: "Spec"))

        try await h.notes.delete(id: note.id)

        #expect(await waitFor { h.model.selectedNoteID == nil })
    }

    // The sidebar can ask to delete a note that is not the one on screen. Posting a message to
    // that screen before it exists loses the request silently; state cannot be missed.
    @Test("a delete asked for anywhere is answered on the note's own screen")
    func deleteRequestSurvivesTheNavigation() async throws {
        let h = try await makeHarness()
        let root = try #require(await h.model.addNote(title: "Spec"))
        _ = await h.model.addNote(title: "§4", under: root.id)
        #expect(await waitFor { h.model.notes.count == 2 })

        h.model.requestDelete(noteID: root.id)

        #expect(h.model.notePendingDelete?.id == root.id)
        await h.model.confirmDelete()
        #expect(h.model.notePendingDelete == nil)
        #expect(await waitFor { h.model.notes.isEmpty })
    }

    @Test("cancelling a delete leaves the note alone")
    func cancelledDeleteKeepsTheNote() async throws {
        let h = try await makeHarness()
        let note = try #require(await h.model.addNote(title: "Spec"))
        #expect(await waitFor { h.model.notes.count == 1 })

        h.model.requestDelete(noteID: note.id)
        h.model.cancelDelete()
        await h.model.confirmDelete()

        #expect(h.model.notes.map(\.id) == [note.id])
    }

    @Test("a pending delete for a note that disappears elsewhere is dropped")
    func pendingDeleteIsPruned() async throws {
        let h = try await makeHarness()
        let note = try #require(await h.model.addNote(title: "Spec"))
        #expect(await waitFor { h.model.notes.count == 1 })
        h.model.requestDelete(noteID: note.id)

        try await h.notes.delete(id: note.id)

        #expect(await waitFor { h.model.notePendingDelete == nil })
    }

    @Test("moving a note into its own branch is refused, and says so")
    func moveIntoOwnBranchIsRefused() async throws {
        let h = try await makeHarness()
        let root = try #require(await h.model.addNote(title: "Spec"))
        let child = try #require(await h.model.addNote(title: "§4", under: root.id))
        #expect(await waitFor { h.model.notes.count == 2 })

        await h.model.moveNote(root.id, under: child.id, at: 0)

        #expect(h.model.lastError == "A note cannot be moved inside itself.")
        #expect(h.model.notes.first { $0.id == root.id }?.parentId == nil)
    }

    @Test("indenting nests a note under the sibling above it")
    func indentNestsUnderPreviousSibling() async throws {
        let h = try await makeHarness()
        let first = try #require(await h.model.addNote(title: "A"))
        let second = try #require(await h.model.addNote(title: "B"))
        #expect(await waitFor { h.model.notes.count == 2 })

        await h.model.indentNote(second.id)

        #expect(await waitFor {
            h.model.noteTree.map(\.item.title) == ["A"]
                && h.model.noteTree.first?.children.map(\.item.title) == ["B"]
        })
        #expect(h.model.notes.first { $0.id == second.id }?.parentId == first.id)
    }

    @Test("the first note among its siblings has nothing to indent under")
    func indentDoesNothingForTheFirstSibling() async throws {
        let h = try await makeHarness()
        let first = try #require(await h.model.addNote(title: "A"))
        _ = await h.model.addNote(title: "B")
        #expect(await waitFor { h.model.notes.count == 2 })

        await h.model.indentNote(first.id)

        #expect(h.model.notes.first { $0.id == first.id }?.parentId == nil)
        #expect(h.model.lastError == nil)
    }

    @Test("outdenting lifts a note to sit just after its former parent")
    func outdentLandsAfterTheFormerParent() async throws {
        let h = try await makeHarness()
        let parent = try #require(await h.model.addNote(title: "A"))
        _ = await h.model.addNote(title: "Z")
        let child = try #require(await h.model.addNote(title: "A1", under: parent.id))
        #expect(await waitFor { h.model.notes.count == 3 })

        await h.model.outdentNote(child.id)

        #expect(await waitFor { h.model.noteTree.map(\.item.title) == ["A", "A1", "Z"] })
    }

    @Test("a top-level note has nowhere to outdent to")
    func outdentDoesNothingAtTheTopLevel() async throws {
        let h = try await makeHarness()
        let note = try #require(await h.model.addNote(title: "A"))

        await h.model.outdentNote(note.id)

        #expect(h.model.notes.first?.parentId == nil)
        #expect(h.model.lastError == nil)
    }

    @Test("renaming a note reaches the outline without a reload")
    func renameIsObserved() async throws {
        let h = try await makeHarness()
        let note = try #require(await h.model.addNote(title: "Untitled"))

        await h.model.renameNote(note.id, to: "  Spec  ")

        #expect(await waitFor { h.model.notes.first?.title == "Spec" })
    }

    @Test("a blank rename leaves the title as it was")
    func blankRenameIsRejected() async throws {
        let h = try await makeHarness()
        let note = try #require(await h.model.addNote(title: "Spec"))
        #expect(await waitFor { h.model.notes.count == 1 })

        await h.model.renameNote(note.id, to: "   ")

        #expect(h.model.notes.first?.title == "Spec")
    }

    @Test("a note's path is the breadcrumb from the root down to it")
    func pathIsTheBreadcrumb() async throws {
        let h = try await makeHarness()
        let root = try #require(await h.model.addNote(title: "Spec"))
        let child = try #require(await h.model.addNote(title: "§4", under: root.id))
        let leaf = try #require(await h.model.addNote(title: "§4.1", under: child.id))
        #expect(await waitFor { h.model.notes.count == 3 })

        #expect(h.model.path(to: leaf.id).map(\.title) == ["Spec", "§4", "§4.1"])
        #expect(h.model.path(to: root.id).map(\.title) == ["Spec"])
        #expect(h.model.path(to: "gone").isEmpty)
    }

    @Test("renaming the project reaches the screen without a reload")
    func projectRenameIsObserved() async throws {
        let h = try await makeHarness()

        await h.model.rename(to: "ASD Tracker")

        #expect(await waitFor { h.model.project.title == "ASD Tracker" })
    }

    @Test("clearing the summary stores nothing rather than an empty string")
    func blankSummaryBecomesNil() async throws {
        let h = try await makeHarness()
        await h.model.setSummary("One line")
        #expect(await waitFor { h.model.project.summary == "One line" })

        await h.model.setSummary("   ")

        #expect(await waitFor { h.model.project.summary == nil })
    }
}
