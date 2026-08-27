import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// What a project *is*: its name, the boards it gathers, its notes — and where it is deleted.
///
/// The sidebar is where these are used day to day; this screen is where they are arranged. It
/// keeps the distinction visible throughout: boards are gathered here, notes are owned here.
struct ProjectHomeView: View {
    let model: ProjectModel
    let onOpenBoard: (Board) -> Void
    let onOpenNote: (Note) -> Void
    /// The project was deleted; the window owns what to show next.
    let onDeleted: () -> Void

    @State private var title: String
    @State private var summary: String
    @State private var isConfirmingDelete = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case title
        case summary
    }

    init(
        model: ProjectModel,
        onOpenBoard: @escaping (Board) -> Void,
        onOpenNote: @escaping (Note) -> Void,
        onDeleted: @escaping () -> Void
    ) {
        self.model = model
        self.onOpenBoard = onOpenBoard
        self.onOpenNote = onOpenNote
        self.onDeleted = onDeleted
        _title = State(initialValue: model.project.title)
        _summary = State(initialValue: model.project.summary ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                boardsSection
                notesSection
                dangerSection
            }
            .padding(Spacing.xxl)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .surface(.canvas)
        .navigationTitle(model.project.title)
        .safeAreaInset(edge: .bottom) {
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Typography.control)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.softFill(Palette.failure))
            }
        }
        .onChange(of: model.isDeleted) { _, deleted in
            if deleted { onDeleted() }
        }
        .onChange(of: model.project) { _, project in
            // The record can change from elsewhere. Only take it while the field is not being
            // typed in, or the caret jumps mid-word.
            if focus != .title { title = project.title }
            if focus != .summary { summary = project.summary ?? "" }
        }
        .confirmationDialog(
            "Delete the project “\(model.project.title)”?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Project", role: .destructive) {
                Task { await model.deleteProject() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Says plainly which half survives: people reasonably fear that deleting a project
            // takes the boards, and the sessions hanging off their tasks, with it.
            Text(model.deleteExplanation)
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .top, spacing: Spacing.lg) {
            ProjectSwatch(id: model.project.id, size: 44)
                .padding(.top, Spacing.xs)

            VStack(alignment: .leading, spacing: Spacing.sm) {
                TextField("Project name", text: $title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .focused($focus, equals: .title)
                    .onSubmit { Task { await model.rename(to: title) } }

                TextField("What this project is about", text: $summary, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1...4)
                    .focused($focus, equals: .summary)
                    .onSubmit { Task { await model.setSummary(summary) } }
            }
        }
        .onChange(of: focus) { previous, _ in
            // Committing on blur as well as on Return: a click elsewhere is not a cancel.
            switch previous {
            case .title: Task { await model.rename(to: title) }
            case .summary: Task { await model.setSummary(summary) }
            case nil: break
            }
        }
    }

    private var boardsSection: some View {
        Card {
            HStack {
                SectionTitle(text: "Boards", count: model.boards.count)
                Spacer()
                if model.boardsAvailableToAdd.isEmpty {
                    Text("Every board is here")
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textQuaternary)
                } else {
                    Menu("Add Board") {
                        ForEach(model.boardsAvailableToAdd) { board in
                            Button(board.title) { Task { await model.addBoard(board) } }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            if model.boards.isEmpty {
                Text("A project gathers boards. Add one and it shows up in the sidebar under this project.")
                    .font(Typography.cardBody)
                    .foregroundStyle(Palette.textTertiary)
            } else {
                ForEach(model.boards) { board in
                    Row(
                        icon: board.isReadOnly ? "arrow.triangle.merge" : "square.stack",
                        title: board.title,
                        open: { onOpenBoard(board) }
                    ) {
                        // No confirmation: the board, its cards and their sessions are all
                        // untouched — only this project stops pointing at it. Disabled when this
                        // is its only project, since the sidebar could then never show it again.
                        Button("Remove from Project") {
                            Task { await model.removeBoard(board) }
                        }
                        .disabled(!model.canRemoveBoard(board))
                    }
                }
            }
        }
    }

    private var notesSection: some View {
        Card {
            HStack {
                SectionTitle(text: "Notes", count: model.notes.count)
                Spacer()
                Button("New Note") {
                    Task {
                        if let note = await model.addNote() { onOpenNote(note) }
                    }
                }
                .buttonStyle(GhostButtonStyle())
            }

            if model.notes.isEmpty {
                Text("Notes live under the project and nest as deep as you like.")
                    .font(Typography.cardBody)
                    .foregroundStyle(Palette.textTertiary)
            } else {
                // The tree is in the sidebar; here the useful cut is what was touched last.
                ForEach(recentNotes, id: \.id) { note in
                    Row(icon: "text.alignleft", title: note.displayTitle, subtitle: breadcrumb(of: note)) {
                        onOpenNote(note)
                    }
                }
            }
        }
    }

    private var dangerSection: some View {
        Card {
            SectionTitle(text: "Danger Zone", count: nil)
            HStack {
                VStack(alignment: .leading, spacing: Spacing.hairline) {
                    Text("Delete this project")
                        .font(Typography.controlEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                    Text(model.deleteExplanation)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.md)
                Button("Delete…") { isConfirmingDelete = true }
                    .buttonStyle(GhostButtonStyle(tint: Palette.failure))
            }
        }
    }

    /// The five most recently edited notes.
    private var recentNotes: [Note] {
        model.notes.sorted { $0.updatedAt > $1.updatedAt }.prefix(5).map { $0 }
    }

    /// Where a note sits, so a flat list of recents is not ambiguous between two "§4"s.
    private func breadcrumb(of note: Note) -> String? {
        let ancestors = model.path(to: note.id).dropLast()
        guard !ancestors.isEmpty else { return nil }
        return ancestors.map(\.displayTitle).joined(separator: " › ")
    }
}

// MARK: - Pieces

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            content
        }
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.raised, radius: .large)
    }
}

private struct SectionTitle: View {
    let text: LocalizedStringKey
    let count: Int?

    var body: some View {
        HStack(spacing: Spacing.sm - 2) {
            SectionHeader(text)
            if let count {
                CountBadge(count: count)
            }
        }
    }
}

private struct Row<Menu: View>: View {
    let icon: String
    let title: String
    var subtitle: String?
    let open: () -> Void
    @ViewBuilder var menu: Menu

    init(
        icon: String,
        title: String,
        subtitle: String? = nil,
        open: @escaping () -> Void,
        @ViewBuilder menu: () -> Menu = { EmptyView() }
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.open = open
        self.menu = menu()
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: Spacing.sm + 2) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textTertiary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Typography.cardBody)
                        .foregroundStyle(Palette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(Typography.metadata)
                            .foregroundStyle(Palette.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Spacing.sm)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.textQuaternary)
            }
            .padding(.horizontal, Spacing.md - 2)
            .padding(.vertical, Spacing.sm)
            .surface(.card, radius: .medium)
            .contentShape(Radius.medium.shape)
        }
        .buttonStyle(.plain)
        .contextMenu { menu }
    }
}
