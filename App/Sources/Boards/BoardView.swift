import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// A board as columns of cards.
struct BoardView: View {
    let services: AppServices
    /// The board was deleted from its settings; the sidebar owns what to select next.
    let onDeleted: () -> Void
    /// Terminals belong to the window, not to a board.
    let onOpenTerminal: (Session) -> Void

    @State private var model: BoardModel
    @State private var selectedTask: TaskItem?
    @State private var composingIn: BoardColumn?
    @State private var draftTitle = ""
    @State private var isShowingSettings = false
    @State private var isSyncing = false
    @State private var syncOutcome: String?
    @State private var isInspectorPresented = false

    init(
        services: AppServices,
        board: Board,
        onDeleted: @escaping () -> Void,
        onOpenTerminal: @escaping (Session) -> Void
    ) {
        self.services = services
        self.onDeleted = onDeleted
        self.onOpenTerminal = onOpenTerminal
        _model = State(initialValue: services.makeBoardModel(for: board))
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(model.columns) { column in
                    ColumnView(
                        column: column,
                        tasks: model.tasks(in: column),
                        isEditable: model.isEditable,
                        // A synthesised column is not part of the board, so there is nothing
                        // to rename — the editor explains what it is instead.
                        canRename: model.isEditable
                            && model.configuredColumns.contains { $0.id == column.id },
                        rename: { await model.renameColumn(column, to: $0) },
                        selectedTask: $selectedTask,
                        isComposing: composingIn == column,
                        draftTitle: $draftTitle,
                        startComposing: {
                            draftTitle = ""
                            composingIn = column
                        },
                        commitDraft: { await addTask(to: column) },
                        cancelDraft: { composingIn = nil },
                        drop: { taskID, index in await move(taskID, to: column, at: index) },
                        tallies: { model.tallies(forTask: $0) }
                    )
                }
            }
            .padding(20)
        }
        .background(.background.secondary)
        .navigationTitle(model.board.title)
        .toolbar {
            // Spec §9: a mirror is read-only, so it gets a sync button where a local board gets
            // its editing controls — never a disabled version of them.
            if model.board.isReadOnly {
                Button {
                    Task { await sync() }
                } label: {
                    Label("Sync Now", systemImage: "arrow.clockwise")
                }
                .disabled(isSyncing)
            }

            // Open for a mirror too: its name, its default workspace and its query are the
            // user's, even though its tasks and columns are Jira's.
            Button {
                isShowingSettings = true
            } label: {
                Label("Board Settings", systemImage: "slider.horizontal.3")
            }
            .help(model.isMirror
                ? "Name, workspace, query and deletion"
                : "Name, columns and deletion")
        }
        .sheet(isPresented: $isShowingSettings) {
            BoardSettingsView(
                model: model,
                dismiss: { isShowingSettings = false },
                onDeleted: {
                    isShowingSettings = false
                    onDeleted()
                }
            )
        }
        // A real binding, not `.constant`: the inspector writes back when the user collapses it,
        // and a write that goes nowhere leaves SwiftUI reconciling the same state forever.
        .inspector(isPresented: $isInspectorPresented) {
            if let task = selectedTask {
                TaskDetailView(
                    services: services,
                    task: task,
                    onClose: { selectedTask = nil },
                    onDelete: {
                        await model.delete(task)
                        selectedTask = nil
                    },
                    onOpenTerminal: onOpenTerminal
                )
                .id(task.id)
                .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
            }
        }
        .safeAreaInset(edge: .top) {
            // Spec §9: a sync failure is an unobtrusive indicator on the board, never a modal.
            if let message = model.board.lastSyncError ?? syncOutcome {
                Label(message, systemImage: model.board.lastSyncError == nil
                    ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.callout)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(model.board.lastSyncError == nil
                        ? Color.green.opacity(0.10) : Color.orange.opacity(0.12))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.12))
            }
        }
        .task { model.start() }
        .onChange(of: selectedTask?.id) { _, id in
            isInspectorPresented = id != nil
        }
        .onChange(of: isInspectorPresented) { _, presented in
            if !presented { selectedTask = nil }
        }
        .onChange(of: model.tasks) { _, tasks in
            // Keep the inspector showing the current version of the task, and close it when the
            // task is gone rather than leaving a stale panel open.
            guard let selected = selectedTask else { return }
            selectedTask = tasks.first { $0.id == selected.id }
        }
    }

    private func sync() async {
        isSyncing = true
        defer { isSyncing = false }
        let outcome = await services.makeJiraSyncEngine().sync(board: model.board, full: false)
        syncOutcome = outcome.isSuccess
            ? "Synced: \(outcome.added) added, \(outcome.updated) updated."
            : nil
    }

    private func addTask(to column: BoardColumn) async {
        let title = draftTitle
        draftTitle = ""
        guard await model.addTask(title: title, to: column) != nil else {
            composingIn = nil
            return
        }
        // Stay in the column so several cards can be typed in a row.
        composingIn = column
    }

    private func move(_ taskID: String, to column: BoardColumn, at index: Int) async {
        guard let task = model.tasks.first(where: { $0.id == taskID }) else { return }
        await model.move(task, to: column, at: index)
    }
}

// MARK: - Column

private struct ColumnView: View {
    let column: BoardColumn
    let tasks: [TaskItem]
    let isEditable: Bool
    let canRename: Bool
    let rename: (String) async -> Void
    @Binding var selectedTask: TaskItem?
    let isComposing: Bool
    @Binding var draftTitle: String
    let startComposing: () -> Void
    let commitDraft: () async -> Void
    let cancelDraft: () -> Void
    let drop: (String, Int) async -> Void
    /// The session chips for one card, looked up rather than filtered per card.
    let tallies: (String) -> [SessionTally]

    @FocusState private var isDraftFocused: Bool
    @FocusState private var isTitleFocused: Bool
    @State private var isTargeted = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The header stays put; only the cards move.
            header

            // Cards scroll inside the column rather than stretching it. Without this a column
            // with many cards grows past the window and the ones at the bottom are unreachable.
            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        TaskCardView(
                            task: task,
                            isSelected: selectedTask?.id == task.id,
                            sessions: tallies(task.id)
                        )
                            .onTapGesture { selectedTask = task }
                            .draggable(task.id)
                            // Dropping onto a card inserts before it; dropping on the column
                            // appends.
                            .dropDestination(for: String.self) { ids, _ in
                                guard let id = ids.first, id != task.id else { return false }
                                Task { await drop(id, index) }
                                return true
                            }
                    }

                    if isComposing {
                        draftField
                    } else if isEditable {
                        Button(action: startComposing) {
                            Label("Add card", systemImage: "plus")
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                // Leaves the drop target below the last card reachable.
                .padding(.bottom, 8)
            }
            // No rubber-banding in a column that has nothing to scroll.
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(10)
        .frame(width: 280)
        // Columns take the board's full height, so a short column is still a big drop target
        // and a tall one has somewhere to scroll within.
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            .background,
            in: .rect(cornerRadius: 12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isTargeted ? Color.accentColor : .clear, lineWidth: 2)
        }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            Task { await drop(id, tasks.count) }
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var header: some View {
        HStack {
            if isRenaming {
                TextField("Column name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.headline)
                    .focused($isTitleFocused)
                    .onSubmit { Task { await commitRename() } }
                    .onExitCommand { isRenaming = false }
                    .onChange(of: isTitleFocused) { _, focused in
                        if !focused { Task { await commitRename() } }
                    }
            } else {
                Text(column.title)
                    .font(.headline)
                    // Double-click to rename, matching the sidebar.
                    .onTapGesture(count: 2) { beginRenaming() }
                    .help(canRename ? "Double-click to rename" : "")
            }
            Text("\(tasks.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .capsule)
            Spacer()
        }
        .padding(.horizontal, 4)
        .contextMenu {
            if canRename {
                Button("Rename Column…") { beginRenaming() }
            }
        }
    }

    private func beginRenaming() {
        guard canRename else { return }
        draftName = column.title
        isRenaming = true
        isTitleFocused = true
    }

    private func commitRename() async {
        guard isRenaming else { return }
        isRenaming = false
        await rename(draftName)
    }

    private var draftField: some View {
        TextField("Card title", text: $draftTitle, axis: .vertical)
            .textFieldStyle(.plain)
            .padding(10)
            .background(.background.secondary, in: .rect(cornerRadius: 8))
            .focused($isDraftFocused)
            .onAppear { isDraftFocused = true }
            .onSubmit { Task { await commitDraft() } }
            .onExitCommand(perform: cancelDraft)
    }
}
