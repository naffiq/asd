import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// The new-board wizard: name and shape, columns, then where its agents open.
///
/// Three steps rather than one form because the first question — what kind of board is this —
/// changes the answer to the second, and a form cannot express that. Nothing is written until
/// the last button, so cancelling at any point leaves no board behind.
struct NewBoardSheet: View {
    let services: AppServices
    let model: NewBoardModel
    let cancel: () -> Void
    let created: (Board) -> Void

    @State private var newColumnTitle = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        // A mirror's steps are Jira's, and they have their own wizard. Rather than reproduce it
        // behind this chrome, the sheet hands itself over — Back on its first step comes here.
        if model.isHandedOffToJira {
            JiraWizardView(
                services: services,
                back: { model.goBack() },
                dismiss: cancel,
                onCreated: created
            )
        } else {
            localBody
        }
    }

    private var localBody: some View {
        VStack(spacing: 0) {
            header

            Hairline(color: Palette.hairline)

            Group {
                switch model.step {
                case .kind: kindStep
                case .name: nameStep
                case .columns: columnsStep
                case .workspace: workspaceStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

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
        // Matches the Jira wizard's frame: the sheet must not jump in size when the kind step
        // hands it over.
        .frame(width: 560, height: 600)
        .background(Palette.sidebar)
        .task { await model.load() }
        // The name field is no longer the first thing on screen, so focus follows the step
        // rather than the sheet appearing.
        .onChange(of: model.step) { _, step in
            isNameFocused = step == .name
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.sm - 2) {
                Text("New board")
                    .font(Typography.panelTitle)
                    .foregroundStyle(Palette.textPrimary)
                Text("Columns can be renamed later. Cards keep their history when you move them.")
                    .font(Typography.control)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: Spacing.sm) {
                ForEach(Array(NewBoardModel.Step.allCases.enumerated()), id: \.element) { index, step in
                    if index > 0 {
                        Rectangle()
                            .fill(Palette.hairline)
                            .frame(height: 1)
                            .frame(maxWidth: 24)
                    }
                    StepChip(
                        number: index + 1,
                        title: step.title,
                        state: chipState(for: step),
                        // Going back is always allowed; going forward only once every step in
                        // the way has what it asked for.
                        isReachable: model.canReach(step),
                        select: { model.go(to: step) }
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xl - 4)
        .padding(.bottom, Spacing.lg)
    }

    private func chipState(for step: NewBoardModel.Step) -> StepChip.State {
        if step == model.step { return .current }
        return step < model.step ? .done : .upcoming
    }

    // MARK: - Step 1: what kind of board

    private var kindStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader("What kind of board?")

                KindRow(
                    title: "Local board",
                    summary: "Columns you choose. Tasks you create here and delegate to agents.",
                    systemImage: "square.stack",
                    isSelected: model.kind == .local,
                    select: { model.select(kind: .local) }
                )

                KindRow(
                    title: "Jira mirror",
                    // Said here rather than discovered three steps in: read-only is the whole
                    // shape of the thing, not a footnote.
                    summary: "A read-only copy of a Jira query. Its cards and columns stay Jira's; you can still run agents on them.",
                    systemImage: "arrow.triangle.merge",
                    isSelected: model.kind == .jiraMirror,
                    select: { model.select(kind: .jiraMirror) }
                )
            }
            .padding(Spacing.xl)
        }
    }

    // MARK: - Step 2: name and shape

    private var nameStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader("Name")
                    TextField("e.g. Tracker", text: Binding(
                        get: { model.title },
                        set: { model.title = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onSubmit(advance)

                    if model.isTitleAlreadyUsed {
                        // Not an error: two boards may legitimately share a name. Said out loud
                        // because the usual cause is having made this board already.
                        Label("A board called “\(model.trimmedTitle)” already exists. That is allowed.",
                              systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader("Start from")
                    Text("Columns come from this, and you can change them on the next step.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(BoardPreset.all) { preset in
                        PresetRow(
                            preset: preset,
                            isSelected: model.preset == preset,
                            select: { model.select(preset: preset) }
                        )
                    }
                }
            }
            .padding(Spacing.xl)
        }
    }

    // MARK: - Step 3: columns

    private var columnsStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            List {
                ForEach(model.columns) { column in
                    DraftColumnRow(
                        column: column,
                        canRemove: model.canRemoveColumns,
                        rename: { model.renameColumn(id: column.id, to: $0) },
                        remove: { model.removeColumn(id: column.id) }
                    )
                }
                .onMove { source, destination in
                    model.moveColumns(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.inset)

            HStack {
                TextField("New column", text: $newColumnTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addColumn)
                Button("Add", action: addColumn)
                    .disabled(newColumnTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.md)

            Text("Drag to reorder. A column's name can be changed later without moving a card.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.xl)
                .padding(.vertical, Spacing.sm + 2)
        }
    }

    // MARK: - Step 4: where agents work

    private var workspaceStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader("Where agents open")

                    if model.workspaces.isEmpty {
                        // Spec §5: with nothing to resolve, the launch asks. That is a working
                        // state, not a broken one, so this is information rather than a warning.
                        Label("No workspaces yet. Agents on this board will ask where to open; add a repository under Workspaces to skip that.",
                              systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("", selection: Binding(
                            get: { model.defaultWorkspaceID },
                            set: { model.defaultWorkspaceID = $0 }
                        )) {
                            inheritedOption
                            ForEach(model.workspaces) { workspace in
                                Text(workspace.name).tag(String?.some(workspace.id))
                            }
                        }
                        .labelsHidden()
                        // The whole point of this step is this one choice, so the options are
                        // laid out rather than hidden behind a menu.
                        .pickerStyle(.radioGroup)
                    }

                    Text("A task can still be pointed somewhere else.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                summary
            }
            .padding(Spacing.xl)
        }
    }

    /// Leaving this unset is a real answer, not a skipped one — the board simply follows whatever
    /// the global default is at the time, including after it changes.
    ///
    /// Two `Text`s rather than one interpolated string so both phrasings are extracted for
    /// translation; a `String` built here would reach `Text` as data and be missed.
    /// The tag goes on each branch rather than on the `if`: a `Picker` matches its selection
    /// against tags it finds on the options themselves.
    @ViewBuilder
    private var inheritedOption: some View {
        if let name = globalDefaultWorkspaceName {
            Text("Follow the global default (\(name))").tag(String?.none)
        } else {
            Text("Ask each time").tag(String?.none)
        }
    }

    private var globalDefaultWorkspaceName: String? {
        guard let id = model.globalDefaultWorkspaceID else { return nil }
        return model.workspaces.first { $0.id == id }?.name
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("About to create")
            LabeledContent("Name", value: model.trimmedTitle)
            LabeledContent("Columns", value: model.columns.map(\.title).joined(separator: " · "))
            LabeledContent("Agents open in") { chosenWorkspace }
        }
        .font(.callout)
    }

    @ViewBuilder
    private var chosenWorkspace: some View {
        if let id = model.defaultWorkspaceID,
           let workspace = model.workspaces.first(where: { $0.id == id }) {
            Text(workspace.name)
        } else {
            inheritedOption
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: Spacing.sm + 2) {
            Button("Cancel", role: .cancel, action: cancel)
                .buttonStyle(SoftButtonStyle(height: 30))
                .keyboardShortcut(.cancelAction)
            Spacer(minLength: 0)
            if model.canGoBack {
                Button("Back") { model.goBack() }
                    .buttonStyle(GhostButtonStyle(tint: Palette.textTertiary))
            }
            Button(action: advance) {
                HStack(spacing: Spacing.sm - 1) {
                    Text(model.isLastStep ? "Create board" : "Continue")
                    Keycap("\u{23CE}", onAccent: true)
                }
            }
            .buttonStyle(PrimaryButtonStyle(height: 30))
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canAdvance || model.isCreating)
            .opacity(model.canAdvance && !model.isCreating ? 1 : 0.45)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.md + 2)
        .surface(.chrome)
        .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
    }

    // MARK: - Actions

    /// One action for the primary button and for Return in any field: continue, or finish.
    private func advance() {
        guard model.canAdvance else { return }
        guard model.isLastStep else {
            model.advance()
            return
        }
        Task {
            if let board = await model.create() {
                created(board)
            }
        }
    }

    private func addColumn() {
        let title = newColumnTitle
        newColumnTitle = ""
        model.addColumn(title: title)
    }
}

// MARK: - Step chip

private struct StepChip: View {
    enum State { case done, current, upcoming }

    let number: Int
    let title: LocalizedStringKey
    let state: State
    let isReachable: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: Spacing.sm - 2) {
                ZStack {
                    Circle().fill(fill).frame(width: 18, height: 18)
                    if state == .done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(SwiftUI.Color.white)
                    } else {
                        Text("\(number)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(state == .current
                                ? SwiftUI.Color.white
                                : Palette.textTertiary)
                    }
                }
                Text(title)
                    .font(state == .current ? Typography.controlEmphasis : Typography.control)
                    .foregroundStyle(state == .upcoming
                        ? Palette.textTertiary
                        : Palette.textPrimary)
            }
        }
        .buttonStyle(.plain)
        // A chip that cannot be reached says so by being unclickable, rather than by looking
        // clickable and doing nothing.
        .disabled(!isReachable)
    }

    private var fill: SwiftUI.Color {
        switch state {
        case .done, .current: Palette.accent
        case .upcoming: Palette.controlFill
        }
    }
}

// MARK: - Kind row

private struct KindRow: View {
    let title: LocalizedStringKey
    let summary: LocalizedStringKey
    let systemImage: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: Spacing.md) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.textQuaternary)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    HStack(spacing: Spacing.sm - 2) {
                        Image(systemName: systemImage)
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.textTertiary)
                        Text(title)
                            .font(Typography.controlEmphasis)
                            .foregroundStyle(Palette.textPrimary)
                    }
                    Text(summary)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Palette.accent.opacity(0.12) : Palette.card,
                in: Radius.medium.shape
            )
            .overlay {
                Radius.medium.shape.strokeBorder(
                    isSelected ? Palette.accent.opacity(0.5) : Palette.hairline,
                    lineWidth: 1
                )
            }
            .contentShape(Radius.medium.shape)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Preset row

private struct PresetRow: View {
    let preset: BoardPreset
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: Spacing.md) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.textQuaternary)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: Spacing.sm - 2) {
                    HStack(spacing: Spacing.sm - 2) {
                        Image(systemName: preset.systemImage)
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.textTertiary)
                        Text(preset.name)
                            .font(Typography.controlEmphasis)
                            .foregroundStyle(Palette.textPrimary)
                    }
                    Text(preset.summary)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    // The columns themselves, not a count: "Backlog → Ready → Review" is what
                    // somebody is actually choosing between.
                    FlowLayout(spacing: Spacing.xs + 1) {
                        ForEach(preset.columns) { column in
                            MetaChip(column.title)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Palette.accent.opacity(0.12) : Palette.card,
                in: Radius.medium.shape
            )
            .overlay {
                Radius.medium.shape.strokeBorder(
                    isSelected ? Palette.accent.opacity(0.5) : Palette.hairline,
                    lineWidth: 1
                )
            }
            .contentShape(Radius.medium.shape)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Draft column row

/// The wizard's columns are a draft, not a board — but the row still holds its own text and
/// commits on submit or blur, so a half-typed name is never written and clearing the field does
/// not fight the user for the cursor.
private struct DraftColumnRow: View {
    let column: BoardColumn
    let canRemove: Bool
    let rename: (String) -> Void
    let remove: () -> Void

    @State private var title: String
    @FocusState private var isFocused: Bool

    init(
        column: BoardColumn,
        canRemove: Bool,
        rename: @escaping (String) -> Void,
        remove: @escaping () -> Void
    ) {
        self.column = column
        self.canRemove = canRemove
        self.rename = rename
        self.remove = remove
        _title = State(initialValue: column.title)
    }

    var body: some View {
        HStack(spacing: Spacing.sm + 2) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(Palette.textQuaternary)

            TextField("Name", text: $title)
                .textFieldStyle(.plain)
                .font(Typography.cardBody)
                .foregroundStyle(Palette.textPrimary)
                .focused($isFocused)
                .onSubmit { rename(title) }
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }

            Button(role: .destructive, action: remove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(!canRemove)
            .help(canRemove ? "Remove this column" : "A board needs at least one column")
        }
        .onChange(of: column.title) { _, latest in
            if !isFocused { title = latest }
        }
    }

    /// A blank name is rejected by the model, so the row puts the old one back rather than
    /// showing an empty field that no longer matches anything.
    private func commit() {
        rename(title)
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = column.title
        }
    }
}

extension NewBoardModel.Step {
    var title: LocalizedStringKey {
        switch self {
        case .kind: "Kind"
        case .name: "Name"
        case .columns: "Columns"
        case .workspace: "Workspace"
        }
    }
}
