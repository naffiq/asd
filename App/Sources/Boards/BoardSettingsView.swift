import ASDApp
import ASDCore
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
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                boardSection
                columnsSection
                orphanSection
                dangerSection
            }
            .formStyle(.grouped)

            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.12))
            }

            HStack {
                Spacer()
                Button("Done") {
                    Task {
                        await model.rename(to: name)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
            .background(.bar)
        }
        .frame(width: 520, height: 560)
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

    // MARK: - Sections

    private var boardSection: some View {
        Section("Board") {
            TextField("Name", text: $name)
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
            .help("The default working directory for this board's tasks. A task can override it.")
        }
    }

    private var columnsSection: some View {
        Section {
            ForEach(model.configuredColumns) { column in
                ColumnRow(
                    column: column,
                    cardCount: model.count(in: column),
                    canRemove: model.canRemoveColumn(column),
                    rename: { await model.renameColumn(column, to: $0) },
                    remove: { columnToRemove = column }
                )
            }
            .onMove { source, destination in
                Task { await model.moveColumns(fromOffsets: source, toOffset: destination) }
            }

            HStack {
                TextField("New column", text: $newColumnTitle)
                    .onSubmit { Task { await addColumn() } }
                Button("Add") { Task { await addColumn() } }
                    .disabled(newColumnTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            HStack {
                Text("Columns")
                Spacer()
                Button("Reset") { isConfirmingReset = true }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        } footer: {
            Text("Drag to reorder. Renaming a column never moves a card.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var orphanSection: some View {
        if !model.orphanColumns.isEmpty {
            Section {
                ForEach(model.orphanColumns) { column in
                    LabeledContent(column.title) {
                        Text("^[\(model.count(in: column)) card](inflect: true)")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Not part of this board")
            } footer: {
                // Cards in a status the board does not define would otherwise be invisible, so a
                // column is synthesised for them. Shown separately because it is a symptom.
                Text("These cards are in a status this board has no column for, so one is shown anyway. Move them elsewhere and these will disappear.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var dangerSection: some View {
        Section {
            Button("Delete Board…", role: .destructive) { isConfirmingDelete = true }
        }
    }

    // MARK: - Actions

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

// MARK: - Column row

private struct ColumnRow: View {
    let column: BoardColumn
    let cardCount: Int
    let canRemove: Bool
    let rename: (String) async -> Void
    let remove: () -> Void

    @State private var title: String
    @FocusState private var isFocused: Bool

    init(
        column: BoardColumn,
        cardCount: Int,
        canRemove: Bool,
        rename: @escaping (String) async -> Void,
        remove: @escaping () -> Void
    ) {
        self.column = column
        self.cardCount = cardCount
        self.canRemove = canRemove
        self.rename = rename
        self.remove = remove
        _title = State(initialValue: column.title)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .font(.caption)

            TextField("Name", text: $title)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { Task { await rename(title) } }
                .onChange(of: isFocused) { _, focused in
                    if !focused { Task { await rename(title) } }
                }

            Text("\(cardCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .capsule)

            Button(role: .destructive, action: remove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(!canRemove)
            .help(canRemove ? "Remove this column" : "A board needs at least one column")
        }
        // The stored title is the source of truth; a rename from elsewhere must win over the
        // draft this row is holding.
        .onChange(of: column.title) { _, latest in
            if !isFocused { title = latest }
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
        VStack(alignment: .leading, spacing: 16) {
            Text("Remove the column “\(column.title)”?")
                .font(.headline)

            if cardCount == 0 {
                Text("The column is empty.")
                    .foregroundStyle(.secondary)
            } else {
                Text("^[\(cardCount) card](inflect: true) will move to another column. No card is deleted.")
                    .foregroundStyle(.secondary)
                Picker("Move cards to", selection: $destination) {
                    ForEach(destinations) { candidate in
                        Text(candidate.title).tag(BoardColumn?.some(candidate))
                    }
                }
                .pickerStyle(.menu)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                Button("Remove", role: .destructive) {
                    Task { await remove(cardCount == 0 ? nil : destination) }
                }
                .disabled(cardCount > 0 && destination == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { destination = destinations.first }
    }
}
