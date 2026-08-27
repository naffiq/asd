import AppKit
import ASDApp
import ASDCore
import ASDData
import ASDJira
import SwiftUI

/// Sidebar plus content. The sidebar is scoped to one project at a time: its boards, its notes
/// and its terminals are all right there, so nothing has to be "opened" to be reached.
struct RootView: View {
    let services: AppServices

    @State private var scope: ProjectScopeModel
    @State private var terminals: TerminalTabsModel
    @State private var onboarding: OnboardingModel?
    @State private var selection: SidebarItem = .projectHome

    /// The project the window is in. Nil only in the blink before the first one is ready — the
    /// app always has a project, making one if the database has none. Rebuilt when the scope
    /// changes, so the sidebar and the detail share one set of observations.
    @State private var project: ProjectModel?

    /// Naming a project goes through one prompt. Two `.alert` modifiers on one view do not both
    /// work: one is presented and the other silently ignored.
    @State private var prompt: NamePrompt?
    @State private var promptText = ""

    /// The new-board wizard, alive only while its sheet is up.
    @State private var newBoard: NewBoardModel?

    /// ⌘K, alive only while it is open. Rebuilt each time so it indexes what is there now
    /// rather than what was there when the window opened.
    @State private var palette: CommandPaletteModel?

    init(services: AppServices) {
        self.services = services
        _scope = State(initialValue: services.makeProjectScopeModel())
        _terminals = State(initialValue: services.makeTerminalTabsModel())
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .task {
            scope.start()
            terminals.start()
            // Invariant §2.3: the registry is stale by default. This is what makes it true again
            // — on launch, then every 15 seconds.
            services.reconciler.start()
            // Spec §13.2: the port is different every launch, so the settings entry is rewritten
            // here rather than assumed to still be right.
            await services.hooks.start()
            if onboarding == nil {
                let model = services.makeOnboardingModel { NSWorkspace.shared.open($0) }
                onboarding = model
                await model.refresh()
            }
        }
        // Leaving the hooks installed would point every `claude` on the machine at a port
        // nothing is listening on, for as long as the app stays closed.
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
        ) { _ in
            Task { await services.hooks.stop() }
        }
        // The scope owns which project model exists. Rebuilding it here, once, keeps the sidebar
        // and the detail on the same instance instead of each starting its own observations.
        .onChange(of: scope.current) { previous, current in
            guard previous?.id != current?.id else { return }
            adopt(current)
        }
        .onReceive(NotificationCenter.default.publisher(for: .asdCloseTabByPolicy)) { _ in
            closeTerminalByPolicy()
        }
        .sheet(isPresented: newBoardBinding) {
            if let newBoard {
                NewBoardSheet(
                    services: services,
                    model: newBoard,
                    cancel: { self.newBoard = nil },
                    created: adopt(newBoard:)
                )
            }
        }
        .sheet(isPresented: paletteBinding) {
            if let palette {
                CommandPaletteView(
                    model: palette,
                    activate: { target in
                        self.palette = nil
                        activate(target)
                    },
                    dismiss: { self.palette = nil }
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .asdOpenCommandPalette)) { _ in
            palette = services.makeCommandPaletteModel(projectID: scope.selectedProjectID)
        }
        .sheet(isPresented: closePromptBinding) {
            if let session = terminals.pendingClose {
                CloseTabDialog(
                    session: session,
                    suggestion: terminals.pendingSuggestion,
                    close: { action, remember in
                        await terminals.resolvePendingClose(action, remember: remember)
                        selectAfterClosing(session.id)
                    }
                )
            }
        }
        // Sleeping suspends every timer, so the first thing to do on waking is to stop trusting
        // the registry (spec §13.7).
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSWorkspace.didWakeNotification,
                object: nil
            )
        ) { _ in
            Task { await services.reconciler.reconcile() }
        }
        // `presenting:` is not decoration. Dismissing an alert clears `isPresented`, which here
        // sets `prompt` back to nil — so an action that reads `prompt` afterwards finds nothing
        // and silently does nothing. The value handed to the closure is captured at presentation
        // time and survives the dismissal.
        .alert(prompt?.title ?? "", isPresented: isPrompting, presenting: prompt) { pending in
            TextField("Name", text: $promptText)
            Button("Cancel", role: .cancel) {}
            Button(pending.confirmTitle) {
                let text = promptText
                Task { await commit(pending, text: text) }
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            ProjectSwitcher(
                scope: scope,
                select: { id in
                    Task { await scope.select(id) }
                    // The old project's boards and notes are about to leave the sidebar;
                    // staying on one of them would show "not found".
                    selection = .projectHome
                },
                newProject: {
                    promptText = ""
                    prompt = .createProject
                },
                openOverview: { selection = .projectHome }
            )

            if scope.adoptedBoardCount > 0 {
                AdoptedBoardsBanner(
                    count: scope.adoptedBoardCount,
                    project: scope.current?.title ?? "",
                    dismiss: { scope.acknowledgeAdoptedBoards() }
                )
            }

            Divider()

            List(selection: $selection) {
                Label("Overview", systemImage: "square.text.square")
                    .tag(SidebarItem.projectHome)
                    .listRowSeparator(.hidden)

                if let project {
                    boardsSection(project)
                    notesSection(project)
                }
                terminalsSections

                Section {
                    Label("All Sessions", systemImage: "terminal")
                        .tag(SidebarItem.allSessions)
                    Label("Workspaces", systemImage: "folder.badge.gearshape")
                        .tag(SidebarItem.workspaces)
                    Label("Jira Connections", systemImage: "arrow.triangle.merge")
                        .tag(SidebarItem.jiraConnections)
                    Label("Setup", systemImage: "checklist")
                        .tag(SidebarItem.setup)
                }
            }

            AgentStatusFooter(
                status: services.hooks.status,
                openSetup: { selection = .setup }
            )
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
    }

    /// The project's boards. There is no "all boards" view any more — a board that belongs to
    /// no project is adopted at launch, so every board is in at least one.
    @ViewBuilder
    private func boardsSection(_ project: ProjectModel) -> some View {
        Section("Boards") {
            ForEach(project.boards) { board in
                BoardRow(board: board, attention: project.attention(onBoard: board.id))
                    .tag(SidebarItem.board(board.id))
                    .contextMenu {
                        Button("Board Settings…") { selection = .board(board.id) }
                        Button("Remove from Project") {
                            Task { await project.removeBoard(board) }
                        }
                        // Absent, not disabled, would hide *why* it cannot be removed; the
                        // model's message says what to do instead.
                        .disabled(!project.canRemoveBoard(board))
                    }
            }

            if project.boards.isEmpty && project.hasLoaded {
                Text("No boards in this project")
                    .foregroundStyle(.tertiary)
                    .selectionDisabled()
            }

            if !project.boardsAvailableToAdd.isEmpty {
                Menu {
                    ForEach(project.boardsAvailableToAdd) { board in
                        Button(board.title) { Task { await project.addBoard(board) } }
                    }
                } label: {
                    Label("Add Existing Board", systemImage: "rectangle.stack.badge.plus")
                }
                .menuStyle(.borderlessButton)
                .foregroundStyle(.secondary)

            }

            Button {
                newBoard = services.makeNewBoardModel()
            } label: {
                Label("New Board", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    /// The project's notes, nested, right in the sidebar — the whole point of scoping.
    @ViewBuilder
    private func notesSection(_ project: ProjectModel) -> some View {
        Section("Notes") {
            OutlineGroup(project.noteTree, children: \.outlineChildren) { node in
                Label(node.item.displayTitle, systemImage: "text.alignleft")
                    .lineLimit(1)
                    .tag(SidebarItem.note(node.id))
                    .contextMenu {
                        Button("Add Sub-note") {
                            Task {
                                if let note = await project.addNote(under: node.id) {
                                    selection = .note(note.id)
                                }
                            }
                        }
                        Divider()
                        Button("Indent") { Task { await project.indentNote(node.id) } }
                        Button("Outdent") { Task { await project.outdentNote(node.id) } }
                            .disabled(node.item.parentId == nil)
                        Divider()
                        Button("Delete…", role: .destructive) {
                            // Show the note first: the prompt says how much of the branch goes
                            // with it, and that is not a thing to answer without seeing it.
                            selection = .note(node.id)
                            project.requestDelete(noteID: node.id)
                        }
                    }
            }

            if project.notes.isEmpty && project.hasLoaded {
                Text("No notes yet")
                    .foregroundStyle(.tertiary)
                    .selectionDisabled()
            }

            Button {
                Task {
                    if let note = await project.addNote() {
                        selection = .note(note.id)
                    }
                }
            } label: {
                Label("New Note", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    /// Terminals belonging to the project, and — separately, never hidden — the ones that do not.
    ///
    /// A tab quietly disappearing when the window changes project reads exactly like the agent
    /// having died, which is the one thing this app must never imply.
    @ViewBuilder
    private var terminalsSections: some View {
        let split = project?.splitTerminals(terminals.tabs)
            ?? (here: terminals.tabs, elsewhere: [])

        if !split.here.isEmpty {
            Section("Terminals") {
                ForEach(split.here) { session in
                    terminalRow(session)
                }
            }
        }

        if !split.elsewhere.isEmpty {
            Section("Terminals Elsewhere") {
                ForEach(split.elsewhere) { session in
                    terminalRow(session)
                }
            }
        }
    }

    private func terminalRow(_ session: Session) -> some View {
        Label(session.displayTitle, systemImage: "apple.terminal")
            .tag(SidebarItem.terminal(session.id))
            .contextMenu {
                Button("Close Tab…") { closeTerminal(session.id) }
            }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .projectHome:
            if let project {
                ProjectHomeView(
                    model: project,
                    onOpenBoard: { selection = .board($0.id) },
                    onOpenNote: { selection = .note($0.id) },
                    onDeleted: { selection = .setup }
                )
                .id(project.project.id)
            } else {
                // The blink before the first project is ready, not a state to explain.
                ProgressView()
            }

        case .board(let id):
            // `allBoards`, not just the project's: a board opened a moment before it was removed
            // from the project should still draw rather than flash "not found".
            if let board = project?.allBoards.first(where: { $0.id == id }) {
                BoardView(
                    services: services,
                    board: board,
                    onDeleted: { selection = .setup },
                    onOpenTerminal: openTerminal
                )
                .id(board.id)
            } else {
                ContentUnavailableView("Board not found", systemImage: "questionmark.folder")
            }

        case .note(let id):
            if let project {
                NoteDetailView(
                    model: project,
                    noteID: id,
                    onOpenNote: { selection = .note($0.id) },
                    onDeleted: { selection = .projectHome }
                )
                .id(id)
            } else {
                ProgressView()
            }

        case .terminal(let id):
            if let session = terminals.tab(id: id),
               let command = services.makeSessionLauncher().attachCommand(for: session) {
                TerminalPaneView(
                    session: session,
                    command: command,
                    onDetach: { closeTerminal(id) },
                    // The attach process ending is the earliest evidence that something changed
                    // — the agent exited, or the user detached. Checking now beats waiting for
                    // the next tick.
                    onProcessExit: { Task { await services.reconciler.reconcile() } }
                )
                .id(id)
            } else {
                ContentUnavailableView("Session is no longer available", systemImage: "terminal")
            }

        case .workspaces:
            WorkspacesView(services: services)

        case .jiraConnections:
            JiraConnectionsView(services: services)

        case .setup:
            if let onboarding {
                OnboardingView(model: onboarding, hooks: services.hooks)
            } else {
                ProgressView()
            }

        case .allSessions:
            AllSessionsView(services: services, onOpenTerminal: openTerminal)
        }
    }

    // MARK: - Scope

    /// Swaps in the model for the project now in view, tearing the previous one's observations
    /// down and writing out anything it was holding.
    private func adopt(_ next: Project?) {
        let previous = project
        Task {
            await previous?.flushPendingBody()
            previous?.stop()
        }

        guard let next else {
            project = nil
            return
        }
        let model = services.makeProjectModel(for: next)
        model.start()
        project = model
    }

    // MARK: - Prompt

    private var closePromptBinding: Binding<Bool> {
        Binding(
            get: { terminals.pendingClose != nil },
            set: { if !$0 { Task { await terminals.resolvePendingClose(.cancel, remember: false) } } }
        )
    }

    private var paletteBinding: Binding<Bool> {
        Binding(
            get: { palette != nil },
            set: { if !$0 { palette = nil } }
        )
    }

    private var newBoardBinding: Binding<Bool> {
        Binding(
            get: { newBoard != nil },
            set: { if !$0 { newBoard = nil } }
        )
    }

    private var isPrompting: Binding<Bool> {
        Binding(
            get: { prompt != nil },
            set: { if !$0 { prompt = nil } }
        )
    }

    // MARK: - Terminals

    private func openTerminal(_ session: Session) {
        terminals.open(session)
        selection = .terminal(session.id)
    }

    /// Closing a tab asks first, unless the user has already decided (spec §7).
    private func closeTerminal(_ id: String) {
        Task {
            if await terminals.requestClose(sessionID: id) {
                selectAfterClosing(id)
            }
        }
    }

    /// ⌥⌘W: close by the current policy, without the dialog.
    private func closeTerminalByPolicy() {
        guard case .terminal(let id) = selection else { return }
        Task {
            await terminals.closeByPolicy(sessionID: id)
            selectAfterClosing(id)
        }
    }

    private func selectAfterClosing(_ id: String) {
        guard selection == .terminal(id), !terminals.isOpen(sessionID: id) else { return }
        selection = terminals.activeSessionID.map(SidebarItem.terminal) ?? .setup
    }

    /// What a palette row does. The window is the only thing that knows what "open this" means
    /// for a tab, a board or a sheet, which is why the palette hands back a target rather than
    /// running a closure of its own.
    private func activate(_ target: PaletteTarget) {
        switch target {
        case .board(let id):
            selection = .board(id)

        case .note(let id):
            selection = .note(id)

        case .task(_, let boardID):
            // Cards are opened by opening the board they are on and letting the inspector
            // follow the selection — a task with no board has nowhere to be shown.
            if let boardID { selection = .board(boardID) }

        case .session(let id):
            // The registry is stale by default (invariant §2.3), so the session is re-read
            // rather than taken from the index the palette built when it opened.
            Task {
                guard let session = try? await services.sessions.session(id: id) else { return }
                openTerminal(session)
            }

        case .command(let command):
            run(command)
        }
    }

    private func run(_ command: PaletteCommand) {
        switch command {
        case .openAllSessions: selection = .allSessions
        case .openWorkspaces: selection = .workspaces
        case .openJiraConnections: selection = .jiraConnections
        case .openSetup: selection = .setup
        case .newBoard: newBoard = services.makeNewBoardModel()
        case .newNote:
            Task {
                if let note = await project?.addNote() { selection = .note(note.id) }
            }
        }
    }

    private func commit(_ pending: NamePrompt, text: String) async {
        promptText = ""
        switch pending {
        case .createProject:
            if await scope.create(title: text) != nil {
                selection = .projectHome
            }
        }
    }

    /// A new board is always gathered into the project in view. Creating one and finding it
    /// outside would be a small betrayal every time — the same reason the Jira wizard does it.
    private func adopt(newBoard board: Board) {
        newBoard = nil
        Task { await project?.addBoard(board) }
        selection = .board(board.id)
    }
}

/// Only creating needs a prompt of its own; renaming happens on the thing being renamed. Boards
/// have outgrown this: they get the wizard in `NewBoardSheet`, which asks for their columns and
/// their workspace as well as their name.
private enum NamePrompt {
    case createProject

    var title: LocalizedStringKey {
        switch self {
        case .createProject: "New Project"
        }
    }

    var confirmTitle: LocalizedStringKey {
        switch self {
        case .createProject: "Create"
        }
    }
}

/// Says so when boards that belonged to no project were gathered into this one. Rearranging the
/// sidebar without a word would look like the app had lost them.
private struct AdoptedBoardsBanner: View {
    let count: Int
    let project: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .foregroundStyle(.secondary)
            Text("\(count) board\(count == 1 ? "" : "s") that belonged to no project moved to \(project).")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .background(.quaternary.opacity(0.5))
    }
}

/// A board in the sidebar.
///
/// Deliberately has no double-click handler: in a sidebar a double-click means "open this", and
/// hanging a rename off it puts a modal alert in the way of opening a board. Renaming is on the
/// context menu and in the board's own toolbar.
private struct BoardRow: View {
    let board: Board
    /// The most urgent thing happening on this board, if anything is. Nil is the common case
    /// and draws nothing — the badge is only worth having because it is rare.
    let attention: (state: SessionState, count: Int)?

    var body: some View {
        HStack(spacing: Spacing.sm + 1) {
            Label(board.title, systemImage: board.isReadOnly ? "arrow.triangle.merge" : "square.stack")
                .lineLimit(1)

            Spacer(minLength: Spacing.xs)

            if let attention {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: attention.state.symbolName)
                        .font(.system(size: 8, weight: .bold))
                    // The count is left off when there is only one: "! 1" is a number nobody
                    // needed, and the symbol had already said everything.
                    if attention.count > 1 {
                        Text("\(attention.count)")
                            .font(Typography.numericSmall)
                    }
                }
                .foregroundStyle(attention.state.tint)
                .help("\(attention.count) \(attention.state.displayName)")
            } else if board.isReadOnly {
                // Says why this board has no "+" on it before anybody goes looking for one.
                Text("mirror")
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textQuaternary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum SidebarItem: Hashable {
    /// The project itself: what it gathers, and its settings.
    case projectHome
    case board(String)
    case note(String)
    case terminal(String)
    case allSessions
    case workspaces
    case jiraConnections
    case setup
}

/// Placeholder for a section a later milestone delivers. Names the milestone so the screen is
/// informative rather than an apology.
struct NotYetView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let milestone: String
    let description: LocalizedStringKey

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            VStack(spacing: 10) {
                Text(description)
                Text("Coming in \(milestone).")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .navigationTitle(title)
    }
}


/// Whether the app is hearing from agents at all.
///
/// Spec §13.2 and §13.4: the hooks are reinstalled on every launch because the port changes, and
/// when that fails every session state silently stops updating — which reads as the app being
/// broken rather than as one setting being wrong. This is the line that says which it is.
private struct AgentStatusFooter: View {
    let status: HookService.Status
    let openSetup: () -> Void

    var body: some View {
        Button(action: openSetup) {
            HStack(spacing: Spacing.sm) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                    .shadow(color: tint.opacity(0.6), radius: 4)

                VStack(alignment: .leading, spacing: 1) {
                    Text(headline)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(Typography.numericSmall)
                            .foregroundStyle(Palette.textQuaternary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.sm + 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
        .help("Open Setup")
    }

    private var tint: SwiftUI.Color {
        switch status {
        case .running: Palette.running
        case .notInstalled: Palette.attention
        case .stopped: Palette.idle
        }
    }

    private var headline: String {
        switch status {
        case .running: "Claude Code · connected"
        case .notInstalled: "Session updates are not arriving"
        case .stopped: "Session updates are off"
        }
    }

    private var detail: String? {
        switch status {
        case .running(let endpoint): endpoint.absoluteString
        case .notInstalled(let reason): reason
        case .stopped: nil
        }
    }
}
