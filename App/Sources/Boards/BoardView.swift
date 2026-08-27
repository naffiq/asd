import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// A board as columns of cards.
///
/// The design's rule for this screen: every card says what its agent is doing, and the board
/// says it again in one line at the bottom, so the state of the work is readable without
/// scrolling. Anything stalled on a person is pulled out into a banner above the columns —
/// waiting for someone to notice an orange card is how an agent sits idle for an hour.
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
            HStack(alignment: .top, spacing: Spacing.lg) {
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
                        tallies: { model.tallies(forTask: $0) },
                        highlight: { model.highlight(forTask: $0) }
                    )
                }
            }
            .padding(.horizontal, Spacing.xl - 4)
            .padding(.top, Spacing.lg)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .surface(.canvas)
        .navigationTitle(model.board.title)
        // The count belongs beside the name, not in a column header: it is a fact about the
        // board, and the window title is where the board names itself.
        .navigationSubtitle(taskCountLabel)
        .toolbar { toolbar }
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
                    highlight: model.highlight(forTask: task.id),
                    onClose: { selectedTask = nil },
                    onDelete: {
                        await model.delete(task)
                        selectedTask = nil
                    },
                    onOpenTerminal: onOpenTerminal
                )
                .id(task.id)
                .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBanners }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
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

    // MARK: - Chrome

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Spec §9: a mirror is read-only, so it gets a sync button where a local board gets its
        // editing controls — never a disabled version of them.
        if model.board.isReadOnly {
            ToolbarItem {
                Button {
                    Task { await sync() }
                } label: {
                    Label("Sync Now", systemImage: "arrow.clockwise")
                }
                .disabled(isSyncing)
            }
        } else {
            ToolbarItem {
                Button {
                    startComposingInFirstColumn()
                } label: {
                    Label("New Task", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                .help("Add a card to the first column  ⌘N")
            }
        }

        // Open for a mirror too: its name, its default workspace and its query are the user's,
        // even though its tasks and columns are Jira's.
        ToolbarItem {
            Button {
                isShowingSettings = true
            } label: {
                Label("Board Settings", systemImage: "slider.horizontal.3")
            }
            .help(model.isMirror
                ? "Name, workspace, query and deletion"
                : "Name, columns and deletion")
        }
    }

    /// What is stalled, and anything the last sync or the last edit went wrong with.
    @ViewBuilder
    private var topBanners: some View {
        VStack(spacing: Spacing.sm) {
            if let waiting = model.awaitingInput.first {
                AttentionBanner(
                    task: waiting.task,
                    highlight: waiting.highlight,
                    others: model.awaitingInput.count - 1,
                    answer: { selectedTask = waiting.task }
                )
            }

            // Spec §9: a sync failure is an unobtrusive indicator on the board, never a modal.
            if let message = model.board.lastSyncError ?? syncOutcome {
                InlineNotice(
                    message,
                    tint: model.board.lastSyncError == nil ? Palette.running : Palette.attention,
                    symbol: model.board.lastSyncError == nil
                        ? "checkmark.circle" : "exclamationmark.triangle"
                )
            }

            if let error = model.lastError {
                InlineNotice(error, tint: Palette.failure, symbol: "exclamationmark.triangle")
            }
        }
        .padding(.horizontal, Spacing.xl - 4)
        .padding(.top, hasBanners ? Spacing.md : 0)
        .padding(.bottom, hasBanners ? 0 : 0)
        .background(Palette.canvas)
    }

    private var hasBanners: Bool {
        model.awaitingInput.first != nil
            || model.board.lastSyncError != nil
            || syncOutcome != nil
            || model.lastError != nil
    }

    /// One line saying how much of the board is in flight, and how to drive it from the keyboard.
    private var footer: some View {
        HStack(spacing: Spacing.lg - 2) {
            ForEach(footerCounts, id: \.state) { entry in
                HStack(spacing: Spacing.xs + 1) {
                    Image(systemName: entry.state.symbolName)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(entry.state.tint)
                    Text(entry.label)
                }
                .font(Typography.metadata)
                .foregroundStyle(Palette.textTertiary)
            }

            Spacer(minLength: Spacing.sm)

            Text("⏎ open · space quick look · ⌘N new card")
                .font(Typography.numericSmall)
                .foregroundStyle(Palette.textQuaternary)
                .lineLimit(1)
        }
        .padding(.horizontal, Spacing.xl - 4)
        .frame(height: 28)
        .surface(.chrome)
        .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
    }

    /// Only the states the board is actually in. A row of zeroes is a row of noise.
    private var footerCounts: [(state: SessionState, label: String)] {
        let counts = model.cardsByState
        return SessionState.byUrgency.compactMap { state in
            guard let count = counts[state], count > 0 else { return nil }
            return (state, "\(count) \(state.displayName.lowercased())")
        }
    }

    private var taskCountLabel: String {
        "\(model.taskCount) task\(model.taskCount == 1 ? "" : "s")"
    }

    // MARK: - Actions

    private func startComposingInFirstColumn() {
        guard model.isEditable, let first = model.columns.first else { return }
        draftTitle = ""
        composingIn = first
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

// MARK: - Banners

/// The board's way of saying "an agent here is stalled on you".
///
/// Quotes the question rather than announcing that one exists: "ASD-138 is waiting" makes
/// somebody open a terminal to find out what for, which is the cost this banner exists to avoid.
private struct AttentionBanner: View {
    let task: TaskItem
    let highlight: SessionHighlight
    /// How many other cards are in the same state. Named, not listed — the banner is one line.
    let others: Int
    let answer: () -> Void

    var body: some View {
        HStack(spacing: Spacing.sm + 2) {
            Image(systemName: SessionState.waitingInput.symbolName)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.attention)

            Text(headline)
                .font(Typography.control)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if others > 0 {
                Text("+\(others) more")
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textTertiary)
            }

            Button("Answer", action: answer)
                .buttonStyle(TintedButtonStyle(tint: Palette.attention, height: 24))
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm + 1)
        .softCallout(Palette.attention)
    }

    private var headline: String {
        let name = task.displayKey ?? task.title
        if let message = highlight.lastMessage, !message.isEmpty {
            return "\(name) is waiting on you — “\(message)”"
        }
        return "\(name) is waiting on you."
    }
}

/// A one-line status message on a tinted strip. Never a dialog: none of these needs an answer.
private struct InlineNotice: View {
    let message: String
    let tint: SwiftUI.Color
    let symbol: String

    init(_ message: String, tint: SwiftUI.Color, symbol: String) {
        self.message = message
        self.tint = tint
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(tint)
            Text(message)
                .font(Typography.control)
                .foregroundStyle(Palette.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .softCallout(tint)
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
    let highlight: (String) -> SessionHighlight?

    @FocusState private var isDraftFocused: Bool
    @FocusState private var isTitleFocused: Bool
    @State private var isTargeted = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            // The header stays put; only the cards move.
            header

            // Cards scroll inside the column rather than stretching it. Without this a column
            // with many cards grows past the window and the ones at the bottom are unreachable.
            ScrollView(.vertical) {
                LazyVStack(spacing: Spacing.sm) {
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        TaskCardView(
                            task: task,
                            isSelected: selectedTask?.id == task.id,
                            sessions: tallies(task.id),
                            highlight: highlight(task.id)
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
                        }
                        .buttonStyle(AddSlotButtonStyle())
                    }
                }
                // Leaves the drop target below the last card reachable.
                .padding(.bottom, Spacing.sm)
            }
            // No rubber-banding in a column that has nothing to scroll.
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.top, Spacing.md)
        .frame(width: 280)
        // Columns take the board's full height, so a short column is still a big drop target
        // and a tall one has somewhere to scroll within.
        .frame(maxHeight: .infinity, alignment: .top)
        // Square along the bottom: the column runs off the bottom of the window rather than
        // ending in mid-air, which is what says "there is more of this below the fold".
        .background(Palette.chrome, in: columnShape)
        .overlay { columnShape.strokeBorder(border, lineWidth: 1) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            Task { await drop(id, tasks.count) }
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var columnShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: Radius.large.value,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: Radius.large.value,
            style: .continuous
        )
    }

    /// A column borrows the colour of the most urgent thing in it. A whole column tinted green
    /// is a legitimate thing to notice from across the room; four tinted columns are not, which
    /// is why only the live states qualify.
    private var border: SwiftUI.Color {
        if isTargeted { return Palette.accent }
        guard let tint = tasks
            .compactMap({ highlight($0.id)?.state })
            .filter({ $0.expectsLiveProcess })
            .min(by: { $0.urgency < $1.urgency })?
            .tint
        else { return Palette.hairline }
        return tint.opacity(0.2)
    }

    private var header: some View {
        HStack(spacing: Spacing.sm) {
            if isRenaming {
                TextField("Column name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(Typography.sectionHeader)
                    .focused($isTitleFocused)
                    .onSubmit { Task { await commitRename() } }
                    .onExitCommand { isRenaming = false }
                    .onChange(of: isTitleFocused) { _, focused in
                        if !focused { Task { await commitRename() } }
                    }
            } else {
                SectionHeader(verbatim: column.title, tint: Palette.textSecondary)
                    // Double-click to rename, matching the sidebar.
                    .onTapGesture(count: 2) { beginRenaming() }
                    .help(canRename ? "Double-click to rename" : "")
            }

            CountBadge(count: tasks.count)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.xs)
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
            .font(Typography.cardTitle)
            .padding(Spacing.md)
            .surface(.card, radius: .medium, stroke: Palette.accent)
            .focused($isDraftFocused)
            .onAppear { isDraftFocused = true }
            .onSubmit { Task { await commitDraft() } }
            .onExitCommand(perform: cancelDraft)
    }
}
