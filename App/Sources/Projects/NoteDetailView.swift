import ASDApp
import ASDData
import SwiftUI

/// One note: where it sits, its title, and its body in Markdown.
struct NoteDetailView: View {
    let model: ProjectModel
    let noteID: String
    let onOpenNote: (Note) -> Void
    /// The note was deleted; the window owns what to show next.
    let onDeleted: () -> Void

    var body: some View {
        Group {
            if let note = model.notes.first(where: { $0.id == noteID }) {
                editor(note)
            } else {
                // Not an error: a note deleted from another screen lands here for a moment.
                ContentUnavailableView("Note not found", systemImage: "text.alignleft")
            }
        }
        .task {
            // Selecting in the sidebar navigates here; the model still has to know, so the note
            // being left behind gets its last keystrokes written out.
            await model.select(noteID: noteID)
        }
        // `presenting:` because dismissing clears the binding first — an action that then read
        // the pending note would find nil and the button would silently do nothing.
        .confirmationDialog(
            "Delete the note “\(model.notePendingDelete?.displayTitle ?? "")”?",
            isPresented: deleteBinding,
            titleVisibility: .visible,
            presenting: model.notePendingDelete
        ) { pending in
            Button(deleteButtonTitle(for: pending.id), role: .destructive) {
                Task {
                    await model.confirmDelete()
                    onDeleted()
                }
            }
            Button("Cancel", role: .cancel) { model.cancelDelete() }
        } message: { pending in
            // Never a fixed sentence: a leaf and a branch of twelve are very different deletions.
            Text(deleteExplanation(for: pending.id))
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { model.notePendingDelete != nil },
            set: { if !$0 { model.cancelDelete() } }
        )
    }

    @ViewBuilder
    private func editor(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            breadcrumb
            NoteEditor(model: model, note: note)
                // A fresh editor per note: its draft is per note, and reusing the view would
                // carry one note's text into the next.
                .id(note.id)
        }
        .surface(.chrome)
        .toolbar {
            Button {
                Task {
                    if let child = await model.addNote(under: noteID) { onOpenNote(child) }
                }
            } label: {
                Label("Add Sub-note", systemImage: "text.append")
            }
            .help("Add a note nested under this one")

            Button {
                Task { await model.outdentNote(noteID) }
            } label: {
                Label("Outdent", systemImage: "increase.indent")
            }
            .disabled(note.parentId == nil)

            Button(role: .destructive) {
                model.requestDelete(noteID: noteID)
            } label: {
                Label("Delete Note", systemImage: "trash")
            }
        }
    }

    /// Where the note sits. Ancestors are buttons, because the reason to look at a breadcrumb is
    /// usually to go up it.
    private var breadcrumb: some View {
        let path = model.path(to: noteID)
        return HStack(spacing: 4) {
            ForEach(Array(path.dropLast().enumerated()), id: \.element.id) { _, ancestor in
                Button(ancestor.displayTitle) { onOpenNote(ancestor) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Palette.textQuaternary)
            }
            Text(path.last?.displayTitle ?? "")
                .foregroundStyle(Palette.textQuaternary)
            Spacer(minLength: 0)
        }
        .font(Typography.metadata)
        .lineLimit(1)
        .padding(.horizontal, Spacing.xl - 4)
        .padding(.top, Spacing.md)
    }

    private func deleteButtonTitle(for id: String) -> String {
        let nested = model.descendantCount(of: id)
        return nested == 0 ? "Delete Note" : "Delete \(nested + 1) Notes"
    }

    private func deleteExplanation(for id: String) -> String {
        let nested = model.descendantCount(of: id)
        return nested == 0
            ? "This note has nothing nested under it."
            : "\(nested) nested \(nested == 1 ? "note" : "notes") will be deleted with it."
    }
}

/// Split out so `@State` starts from the note it is editing rather than being reset by hand.
private struct NoteEditor: View {
    let model: ProjectModel
    let note: Note

    @State private var title: String
    @State private var body_: String
    @FocusState private var isTitleFocused: Bool

    init(model: ProjectModel, note: Note) {
        self.model = model
        self.note = note
        _title = State(initialValue: note.title)
        _body_ = State(initialValue: model.body(of: note))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(Typography.screenTitle)
                .foregroundStyle(Palette.textPrimary)
                .focused($isTitleFocused)
                .onSubmit { commitTitle() }
                .onChange(of: isTitleFocused) { _, focused in
                    if !focused { commitTitle() }
                }
                .padding(.horizontal, Spacing.xl - 4)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.md)

            Hairline(color: Palette.hairline)

            TextEditor(text: $body_)
                .font(Typography.code)
                .foregroundStyle(Palette.textSecondary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.md)
                // Handed to the model on every keystroke; the model coalesces them so typing
                // does not become one transaction per character.
                .onChange(of: body_) { _, text in
                    model.editBody(text, for: note.id)
                }

            footer
        }
        .onDisappear {
            commitTitle()
            Task { await model.flushPendingBody() }
        }
    }

    private var footer: some View {
        HStack {
            Text("Markdown")
                .font(Typography.numericSmall)
                .foregroundStyle(Palette.textQuaternary)
            Spacer(minLength: 0)
            Text("Edited \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(Typography.numericSmall)
                .foregroundStyle(Palette.textQuaternary)
        }
        .padding(.horizontal, Spacing.xl - 4)
        .frame(height: 28)
        .surface(.chrome)
        .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
    }

    private func commitTitle() {
        let pending = title
        Task { await model.renameNote(note.id, to: pending) }
    }
}
