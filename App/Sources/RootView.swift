import AppKit
import ASDApp
import ASDCore
import ASDData
import ASDJira
import SwiftUI

/// Sidebar plus content, the shape the app keeps from here on.
struct RootView: View {
    let services: AppServices

    @State private var boardList: BoardListModel
    @State private var terminals: TerminalTabsModel
    @State private var onboarding: OnboardingModel?
    @State private var selection: SidebarItem = .setup

    /// Naming a board — new or existing — goes through one prompt.
    @State private var prompt: BoardPrompt?
    @State private var promptText = ""
    @State private var isAddingJiraBoard = false

    init(services: AppServices) {
        self.services = services
        _boardList = State(initialValue: services.makeBoardListModel())
        _terminals = State(initialValue: services.makeTerminalTabsModel())
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .task {
            boardList.start()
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
        .onReceive(NotificationCenter.default.publisher(for: .asdCloseTabByPolicy)) { _ in
            closeTerminalByPolicy()
        }
        .sheet(isPresented: $isAddingJiraBoard) {
            JiraWizardView(
                services: services,
                dismiss: { isAddingJiraBoard = false },
                onCreated: { board in selection = .board(board.id) }
            )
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
        List(selection: $selection) {
            Section("Boards") {
                ForEach(boardList.boards) { board in
                    BoardRow(board: board)
                        .tag(SidebarItem.board(board.id))
                        .contextMenu {
                            // Renaming, columns and deletion all live in one screen, so the
                            // context menu points at it rather than duplicating any of them.
                            Button("Board Settings…") { selection = .board(board.id) }
                        }
                }
                if boardList.boards.isEmpty && boardList.hasLoaded {
                    Text("No boards yet")
                        .foregroundStyle(.tertiary)
                        .selectionDisabled()
                }
                Button {
                    promptText = ""
                    prompt = .create
                } label: {
                    Label("New Board", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button {
                    isAddingJiraBoard = true
                } label: {
                    Label("Add Jira Board", systemImage: "arrow.triangle.merge")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if !terminals.tabs.isEmpty {
                Section("Terminals") {
                    ForEach(terminals.tabs) { session in
                        Label(session.displayTitle, systemImage: "apple.terminal")
                            .tag(SidebarItem.terminal(session.id))
                            .contextMenu {
                                Button("Close Tab…") { closeTerminal(session.id) }
                            }
                    }
                }
            }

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
        .navigationSplitViewColumnWidth(min: 200, ideal: 230)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .board(let id):
            if let board = boardList.boards.first(where: { $0.id == id }) {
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

    // MARK: - Prompt

    private var closePromptBinding: Binding<Bool> {
        Binding(
            get: { terminals.pendingClose != nil },
            set: { if !$0 { Task { await terminals.resolvePendingClose(.cancel, remember: false) } } }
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

    private func commit(_ pending: BoardPrompt, text: String) async {
        promptText = ""
        switch pending {
        case .create:
            if let board = await boardList.create(title: text) {
                selection = .board(board.id)
            }
        }
    }

}

/// Only creating a board needs a prompt of its own; renaming happens in the board's settings.
private enum BoardPrompt {
    case create

    var title: LocalizedStringKey {
        switch self {
        case .create: "New Board"
        }
    }

    var confirmTitle: LocalizedStringKey {
        switch self {
        case .create: "Create"
        }
    }
}

/// A board in the sidebar.
///
/// Deliberately has no double-click handler: in a sidebar a double-click means "open this", and
/// hanging a rename off it puts a modal alert in the way of opening a board. Renaming is on the
/// context menu and in the board's own toolbar.
private struct BoardRow: View {
    let board: Board

    var body: some View {
        Label(board.title, systemImage: board.isReadOnly ? "arrow.triangle.merge" : "square.stack")
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum SidebarItem: Hashable {
    case board(String)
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
