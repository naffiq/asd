import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// Everything about a board in one place: its name, where its agents open, its columns, and
/// deleting it.
///
/// Split across a toolbar button, a context menu and a separate columns sheet, these were three
/// places to look for one concept.
struct BoardSettingsView: View {
    let model: BoardModel
    let dismiss: () -> Void
    let onDeleted: () -> Void

    @State private var name: String
    @State private var jql: String
    @State private var newColumnTitle = ""
    @State private var columnToRemove: BoardColumn?
    @State private var isConfirmingReset = false
    @State private var isConfirmingDelete = false
    @FocusState private var isNameFocused: Bool

    init(model: BoardModel, dismiss: @escaping () -> Void, onDeleted: @escaping () -> Void) {
        self.model = model
        self.dismiss = dismiss
        self.onDeleted = onDeleted
        _name = State(initialValue: model.board.title)
        _jql = State(initialValue: model.board.jql ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline(color: Palette.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl - 4) {
                    boardSection
                    if model.isMirror { mirrorSection }
                    columnsSection
                    orphanSection
                    dangerSection
                }
                .padding(Spacing.xl - 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)

            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Typography.control)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.softFill(Palette.failure))
            }

            footer
        }
        .frame(width: 540, height: 600)
        .background(Palette.sidebar)
        .sheet(item: $columnToRemove) { column in
            RemoveColumnSheet(
                column: column,
                cardCount: model.count(in: column),
                destinations: model.configuredColumns.filter { $0.id != column.id },
                cancel: { columnToRemove = nil },
                remove: { destination in
                    await model.removeColumn(column, movingTasksTo: destination)
                    columnToRemove = nil
                }
            )
        }
        .confirmationDialog(
            "Reset columns to the defaults?",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { Task { await model.resetColumnsToDefaults() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cards keep their status, so any that no longer have a column will be shown in one of their own.")
        }
        .confirmationDialog(
            "Delete the board “\(model.board.title)”?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Board", role: .destructive) {
                Task {
                    await model.deleteBoard()
                    onDeleted()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Worth stating plainly: a board is a view onto tasks, not their owner, and people
            // reasonably fear that deleting a board takes the work with it.
            Text(deleteExplanation)
        }
        .onChange(of: model.isDeleted) { _, deleted in
            if deleted { onDeleted() }
        }
    }

    private var deleteExplanation: String {
        model.taskCount == 0
            ? "The board is empty."
            : "Its \(model.taskCount) cards are not deleted — they stay as tasks and remain on any other board they belong to."
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: Spacing.sm + 2) {
            Text("Board settings")
                .font(Typography.paneTitle)
                .foregroundStyle(Palette.textPrimary)
            Text(model.board.title)
                .font(Typography.codeSmall)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)

            Spacer(minLength: 0)

            if model.isMirror {
                MetaChip("read-only", symbol: "arrow.triangle.merge")
            }

            Button(action: commitAndDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textTertiary)
        }
        .padding(.horizontal, Spacing.xl - 4)
        .frame(height: 52)
    }

    private var footer: some View {
        HStack(spacing: Spacing.sm + 2) {
            Spacer(minLength: 0)
            Button(action: commitAndDismiss) {
                HStack(spacing: Spacing.sm - 1) {
                    Text("Done")
                    Keycap("\u{23CE}", onAccent: true)
                }
            }
            .buttonStyle(PrimaryButtonStyle(height: 30))
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Spacing.xl - 4)
        .padding(.vertical, Spacing.md + 2)
        .surface(.chrome)
        .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
    }

    // MARK: - Sections

    private var boardSection: some View {
        SettingsSection("Board") {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                // Not `SheetTextField`: `@FocusState` has to be bound to the `TextField` itself,
                // and a `.focused` on a wrapper view binds to nothing at all.
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(Typography.cardBody)
                    .foregroundStyle(Palette.textPrimary)
                    .padding(.horizontal, Spacing.sm + 2)
                    .frame(height: 32)
                    .surface(
                        .sunken,
                        radius: .small,
                        stroke: isNameFocused ? Palette.accent : Palette.hairline
                    )
                    .focused($isNameFocused)
                    .onSubmit { Task { await model.rename(to: name) } }
                    .onChange(of: isNameFocused) { _, focused in
                        if !focused { Task { await model.rename(to: name) } }
                    }

                Picker("Open agents in", selection: workspaceBinding) {
                    Text("Ask each time").tag(String?.none)
                    ForEach(model.workspaces) { workspace in
                        Text(workspace.name).tag(String?.some(workspace.id))
                    }
                }
                .font(Typography.control)
                .controlSize(.small)
                .help("The default working directory for this board's tasks. A task can override it.")
            }
        }
    }

    /// A mirror's own settings. Read-only applies to what Jira owns — the tasks and the columns
    /// — not to what the board syncs or where its agents open.
    private var mirrorSection: some View {
        SettingsSection("Jira query") {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                TextEditor(text: $jql)
                    .font(Typography.codeSmall)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 70)
                    .padding(Spacing.sm)
                    .surface(.sunken, radius: .small)

                HStack(spacing: Spacing.sm) {
                    Button("Apply Query") {
                        Task { await model.setJQL(jql) }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(jql.trimmingCharacters(in: .whitespaces) == (model.board.jql ?? ""))

                    Spacer(minLength: 0)

                    Picker("Sync every", selection: syncIntervalBinding) {
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                        Text("15 minutes").tag(900)
                        Text("1 hour").tag(3600)
                    }
                    .font(Typography.control)
                    .controlSize(.small)
                    .fixedSize()
                }

                if let synced = model.board.lastSyncedAt {
                    HStack(spacing: Spacing.xs) {
                        Text("Last synced")
                        Text(synced, style: .relative)
                        Text("ago")
                    }
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textTertiary)
                }
                if let error = model.board.lastSyncError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.attention)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SettingsFootnote("Changing the query re-reads the whole board on the next sync.")
            }
        }
    }

    @ViewBuilder
    private var columnsSection: some View {
        if model.isMirror {
            mirroredColumnsSection
        } else {
            editableColumnsSection
        }
    }

    /// A mirror's columns come from its Jira board and are replaced on every full sync, so
    /// editing them here would be undone without warning. Shown, not offered.
    private var mirroredColumnsSection: some View {
        SettingsSection("Columns") {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                SettingsBox {
                    ForEach(Array(model.configuredColumns.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { Hairline() }
                        HStack(spacing: Spacing.sm + 2) {
                            Text(c.title)
                                .font(Typography.cardBody)
                                .foregroundStyle(Palette.textPrimary)
                            Spacer(minLength: 0)
                            CountBadge(count: model.count(in: c))
                        }
                        .padding(.horizontal, Spacing.md)
                        .padding(.vertical, Spacing.sm + 2)
                    }
                }
                SettingsFootnote("Taken from the Jira board, in its order. They are refreshed on every full sync.")
            }
        }
    }

    private var editableColumnsSection: some View {
        SettingsSection("Columns", trailing: {
            Button("Reset") { isConfirmingReset = true }
                .buttonStyle(GhostButtonStyle(tint: Palette.textTertiary))
        }) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                SettingsBox {
                    ForEach(Array(model.configuredColumns.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { Hairline() }
                        ColumnRow(
                            column: c,
                            cardCount: model.count(in: c),
                            canRemove: model.canRemoveColumn(c),
                            moveUp: i > 0 ? { await move(from: i, to: i - 1) } : nil,
                            moveDown: i < model.configuredColumns.count - 1
                                ? { await move(from: i, to: i + 2) } : nil,
                            rename: { await model.renameColumn(c, to: $0) },
                            remove: { columnToRemove = c }
                        )
                    }
                }

                HStack(spacing: Spacing.sm) {
                    SheetTextField(
                        prompt: "New column",
                        text: $newColumnTitle,
                        onSubmit: { Task { await addColumn() } }
                    )
                    Button("Add") { Task { await addColumn() } }
                        .buttonStyle(SoftButtonStyle(height: 32))
                        .disabled(newColumnTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                SettingsFootnote("Renaming a column never moves a card.")
            }
        }
    }

    @ViewBuilder
    private var orphanSection: some View {
        if !model.orphanColumns.isEmpty {
            SettingsSection("Not part of this board") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    SettingsBox {
                        ForEach(Array(model.orphanColumns.enumerated()), id: \.element.id) { i, c in
                            if i > 0 { Hairline() }
                            HStack(spacing: Spacing.sm + 2) {
                                Text(c.title)
                                    .font(Typography.cardBody)
                                    .foregroundStyle(Palette.textSecondary)
                                Spacer(minLength: 0)
                                CountBadge(count: model.count(in: c))
                            }
                            .padding(.horizontal, Spacing.md)
                            .padding(.vertical, Spacing.sm + 2)
                        }
                    }
                    // Cards in a status the board does not define would otherwise be invisible,
                    // so a column is synthesised for them. Shown separately: it is a symptom.
                    SettingsFootnote("These cards are in a status this board has no column for, so one is shown anyway. Move them elsewhere and these will disappear.")
                }
            }
        }
    }

    private var dangerSection: some View {
        Button("Delete Board…") { isConfirmingDelete = true }
            .buttonStyle(GhostButtonStyle(tint: Palette.failure))
    }

    // MARK: - Actions

    private func commitAndDismiss() {
        Task {
            await model.rename(to: name)
            dismiss()
        }
    }

    /// Reordering by button rather than by drag.
    ///
    /// The drag came from `List`'s `onMove`, and this is no longer a `List` — the box is drawn by
    /// hand so it can match every other grouped box in the app. Two buttons on the row are
    /// discoverable in a way a drag handle in a sheet never was.
    private func move(from source: Int, to destination: Int) async {
        await model.moveColumns(fromOffsets: IndexSet(integer: source), toOffset: destination)
    }

    private var syncIntervalBinding: Binding<Int> {
        Binding(
            get: { model.board.syncInterval },
            set: { value in Task { await model.setSyncInterval(value) } }
        )
    }

    private var workspaceBinding: Binding<String?> {
        Binding(
            get: { model.board.defaultWorkspaceId },
            set: { id in Task { await model.setDefaultWorkspace(id) } }
        )
    }

    private func addColumn() async {
        let title = newColumnTitle
        newColumnTitle = ""
        await model.addColumn(title: title)
    }
}

// MARK: - Settings furniture

private struct SettingsSection<Content: View, Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content

    init(
        _ title: LocalizedStringKey,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack {
                SectionHeader(title)
                Spacer(minLength: Spacing.sm)
                trailing
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(.canvas, radius: .medium)
    }
}

private struct SettingsFootnote: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typography.metadata)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Column row

private struct ColumnRow: View {
    let column: BoardColumn
    let cardCount: Int
    let canRemove: Bool
    let moveUp: (() async -> Void)?
    let moveDown: (() async -> Void)?
    let rename: (String) async -> Void
    let remove: () -> Void

    @State private var title: String
    @FocusState private var isFocused: Bool

    init(
        column: BoardColumn,
        cardCount: Int,
        canRemove: Bool,
        moveUp: (() async -> Void)?,
        moveDown: (() async -> Void)?,
        rename: @escaping (String) async -> Void,
        remove: @escaping () -> Void
    ) {
        self.column = column
        self.cardCount = cardCount
        self.canRemove = canRemove
        self.moveUp = moveUp
        self.moveDown = moveDown
        self.rename = rename
        self.remove = remove
        _title = State(initialValue: column.title)
    }

    var body: some View {
        HStack(spacing: Spacing.sm + 2) {
            VStack(spacing: 0) {
                arrow("chevron.up", action: moveUp)
                arrow("chevron.down", action: moveDown)
            }

            TextField("Name", text: $title)
                .textFieldStyle(.plain)
                .font(Typography.cardBody)
                .foregroundStyle(Palette.textPrimary)
                .focused($isFocused)
                .onSubmit { Task { await rename(title) } }
                .onChange(of: isFocused) { _, focused in
                    if !focused { Task { await rename(title) } }
                }

            CountBadge(count: cardCount)

            Button(action: remove) {
                Image(systemName: "trash")
                    .font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .foregroundStyle(canRemove ? Palette.textTertiary : Palette.textQuaternary)
            .disabled(!canRemove)
            .help(canRemove ? "Remove this column" : "A board needs at least one column")
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        // The stored title is the source of truth; a rename from elsewhere must win over the
        // draft this row is holding.
        .onChange(of: column.title) { _, latest in
            if !isFocused { title = latest }
        }
    }

    /// Absent at the ends rather than disabled: an arrow that is drawn and does nothing invites
    /// the click that proves it does nothing.
    @ViewBuilder
    private func arrow(_ symbol: String, action: (() async -> Void)?) -> some View {
        if let action {
            Button { Task { await action() } } label: {
                Image(systemName: symbol)
                    .font(.system(size: 7, weight: .bold))
                    .frame(width: 12, height: 9)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textQuaternary)
        } else {
            SwiftUI.Color.clear.frame(width: 12, height: 9)
        }
    }
}

// MARK: - Removing a column

/// Removing a column that still holds cards has to say where they go — dropping them into a
/// status nothing draws would look like the cards vanished.
private struct RemoveColumnSheet: View {
    let column: BoardColumn
    let cardCount: Int
    let destinations: [BoardColumn]
    let cancel: () -> Void
    let remove: (BoardColumn?) async -> Void

    @State private var destination: BoardColumn?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Text("Remove the column “\(column.title)”?")
                .font(Typography.panelTitle)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if cardCount == 0 {
                Text("The column is empty.")
                    .font(Typography.cardBody)
                    .foregroundStyle(Palette.textTertiary)
            } else {
                Text("^[\(cardCount) card](inflect: true) will move to another column. No card is deleted.")
                    .font(Typography.cardBody)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Move cards to", selection: $destination) {
                    ForEach(destinations) { candidate in
                        Text(candidate.title).tag(BoardColumn?.some(candidate))
                    }
                }
                .font(Typography.control)
                .controlSize(.small)
            }

            HStack(spacing: Spacing.sm + 2) {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel, action: cancel)
                    .buttonStyle(SoftButtonStyle(height: 30))
                    .keyboardShortcut(.cancelAction)
                Button("Remove") {
                    Task { await remove(cardCount == 0 ? nil : destination) }
                }
                .buttonStyle(PrimaryButtonStyle(height: 30, tint: Palette.failure))
                .disabled(cardCount > 0 && destination == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 420)
        .background(Palette.sidebar)
        .onAppear { destination = destinations.first }
    }
}
