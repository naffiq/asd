import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// The task inspector: what the task is, and — the point of this panel — exactly where an agent
/// for it would open and why (spec §5).
struct TaskDetailView: View {
    let services: AppServices
    let onClose: () -> Void
    let onDelete: () async -> Void
    /// Opening a terminal belongs to the window, which owns the tabs.
    let onOpenTerminal: (Session) -> Void

    @State private var model: TaskDetailModel
    @State private var title: String
    @State private var description: String
    @State private var overridePath: String
    @State private var isConfirmingDelete = false

    init(
        services: AppServices,
        task: TaskItem,
        onClose: @escaping () -> Void,
        onDelete: @escaping () async -> Void,
        onOpenTerminal: @escaping (Session) -> Void
    ) {
        self.services = services
        self.onClose = onClose
        self.onDelete = onDelete
        self.onOpenTerminal = onOpenTerminal
        _model = State(initialValue: services.makeTaskDetailModel(for: task))
        _title = State(initialValue: task.title)
        _description = State(initialValue: task.description ?? "")
        _overridePath = State(initialValue: task.workingDirOverride ?? "")
    }

    var body: some View {
        Form {
            // Spec §9: a mirrored task is read-only end to end. The editing controls are absent,
            // not disabled — a greyed-out field still invites the attempt.
            if model.isEditable {
                Section {
                    TextField("Title", text: $title, axis: .vertical)
                        .font(.headline)
                        .onSubmit { Task { await model.setTitle(title) } }
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(3...10)
                }
            } else {
                Section {
                    Text(model.task.title).font(.headline)
                    if let description = model.task.description, !description.isEmpty {
                        Text(description).foregroundStyle(.secondary)
                    }
                    if let url = model.task.externalUrl.flatMap(URL.init(string:)) {
                        Link("Open \(model.task.displayKey ?? "in Jira")", destination: url)
                    }
                } footer: {
                    Text("Mirrored from Jira. Edit it there; this copy follows.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Where an agent would open") {
                WorkingDirectoryRow(outcome: model.workingDirectory)

                Picker("Workspace", selection: workspaceBinding) {
                    Text("Not set").tag(String?.none)
                    ForEach(model.workspaces) { workspace in
                        Text(workspace.name).tag(String?.some(workspace.id))
                    }
                }

                HStack {
                    TextField("Exact path (optional)", text: $overridePath)
                        .onSubmit { Task { await model.setWorkingDirectoryOverride(overridePath) } }
                    Button("Choose…", action: chooseFolder)
                }
            }

            Section("Agent") {
                Button {
                    Task { await model.prepareLaunch() }
                } label: {
                    Label("Run Agent", systemImage: "play.fill")
                }
                .disabled(!model.canRunAgent || model.isLaunching)

                if model.sessions.isEmpty {
                    Text("No sessions yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.sessions) { session in
                        SessionRow(
                            session: session,
                            open: { onOpenTerminal(session) },
                            resume: {
                                if let resumed = await model.resume(session) {
                                    onOpenTerminal(resumed)
                                }
                            }
                        )
                    }
                }
            }

            if !model.boards.isEmpty {
                Section("On boards") {
                    ForEach(model.boards) { board in
                        Label(board.title, systemImage: "square.stack")
                    }
                }
            }

            if let error = model.lastError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            // A mirrored task is not the app's to delete: it belongs to Jira, and the next sync
            // would bring it straight back.
            if model.isEditable {
                Section {
                    Button("Delete Task", role: .destructive) { isConfirmingDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(model.task.title)
        .toolbar {
            Button("Done", action: onClose)
        }
        .task { await model.load() }
        // Committing on focus loss as well as on Return: a field the user clicks away from
        // should keep what they typed.
        .onDisappear {
            Task {
                await model.setTitle(title)
                await model.setDescription(description)
            }
        }
        .sheet(isPresented: launchBinding) {
            if let plan = model.pendingLaunch {
                LaunchSheet(
                    plan: plan,
                    isLaunching: model.isLaunching,
                    cancel: { model.cancelLaunch() },
                    rechoose: { path in await model.prepareLaunch(userChoice: path) },
                    setNote: { note in await model.prepareLaunch(note: note) },
                    setStartsImmediately: { value in
                        await model.prepareLaunch(startsWorkingImmediately: value)
                        await model.rememberStartPreference(value)
                    },
                    setUsesWorktree: { value in
                        await model.prepareLaunch(useWorktree: value)
                    },
                    error: model.lastError,
                    confirm: {
                        if let session = await model.confirmLaunch() {
                            onOpenTerminal(session)
                        }
                    }
                )
            }
        }
        .confirmationDialog(
            "Delete this task?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { Task { await onDelete() } }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { model.pendingLaunch != nil },
            set: { if !$0 { model.cancelLaunch() } }
        )
    }

    private var workspaceBinding: Binding<String?> {
        Binding(
            get: { model.task.workspaceId },
            set: { id in Task { await model.setWorkspace(id) } }
        )
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        overridePath = url.path
        Task { await model.setWorkingDirectoryOverride(url.path) }
    }
}

/// Shows the resolved path, where it came from, and anything worth knowing about it.
private struct WorkingDirectoryRow: View {
    let outcome: WorkingDirectoryOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch outcome {
            case .resolved(let resolution):
                Text(resolution.path)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Text(resolution.provenance)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(resolution.warnings.enumerated()), id: \.offset) { _, warning in
                    Label(text(for: warning), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

            case .needsUserChoice:
                // Spec §13.13: never quietly substitute the home directory.
                Label("No folder set — you will be asked before an agent starts.",
                      systemImage: "questionmark.folder")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(for warning: WorkingDirectoryResolution.Warning) -> String {
        switch warning {
        case .isHomeDirectory:
            "This is your home folder — an agent here can reach everything in it."
        case .existingSessionsElsewhere(let paths):
            "This task already has sessions in \(paths.joined(separator: ", "))."
        }
    }
}


// MARK: - Session row

private struct SessionRow: View {
    let session: Session
    let open: () -> Void
    let resume: () async -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                SessionStateBadge(state: session.state)
                if let branch = session.branch {
                    Text(branch)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(session.startedAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            // Spec §7: a session with no process is not gone — it is resumable, and saying so
            // here is what keeps "Stop" from feeling final.
            if session.state.isAttachable {
                Button("Attach", action: open)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if session.state.isResumable {
                Button("Resume") { Task { await resume() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Launch dialog

/// Spec §5: the resolved path is shown, labelled with where it came from, and editable — the
/// user should never have to guess where an agent is about to open.
private struct LaunchSheet: View {
    let plan: LaunchPlan
    let isLaunching: Bool
    let cancel: () -> Void
    let rechoose: (String) async -> Void
    let setNote: (String) async -> Void
    let setStartsImmediately: (Bool) async -> Void
    let setUsesWorktree: (Bool) async -> Void
    /// Surfaced here because a launch that fails leaves the dialog open, and without this the
    /// button simply appears to do nothing.
    let error: String?
    let confirm: () async -> Void

    @State private var editedPath: String
    @State private var note = ""
    @State private var showsContext = false

    init(
        plan: LaunchPlan,
        isLaunching: Bool,
        cancel: @escaping () -> Void,
        rechoose: @escaping (String) async -> Void,
        setNote: @escaping (String) async -> Void,
        setStartsImmediately: @escaping (Bool) async -> Void,
        setUsesWorktree: @escaping (Bool) async -> Void,
        error: String?,
        confirm: @escaping () async -> Void
    ) {
        self.plan = plan
        self.isLaunching = isLaunching
        self.cancel = cancel
        self.rechoose = rechoose
        self.setNote = setNote
        self.setStartsImmediately = setStartsImmediately
        self.setUsesWorktree = setUsesWorktree
        self.error = error
        self.confirm = confirm
        _editedPath = State(initialValue: plan.directory.path ?? "")
        _note = State(initialValue: plan.note ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Working directory") {
                    HStack {
                        TextField("Path", text: $editedPath)
                            .font(.callout.monospaced())
                            .onSubmit { Task { await rechoose(editedPath) } }
                        Button("Choose…", action: chooseFolder)
                    }

                    if let resolution = plan.directory.resolution {
                        Text(resolution.provenance)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(Array(resolution.warnings.enumerated()), id: \.offset) { _, warning in
                            Label(text(for: warning), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Label("No folder is configured. Pick one to continue.",
                              systemImage: "questionmark.folder")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("What will happen") {
                    if let impediment = plan.impediment {
                        // Caught while planning, so the way out is offered here rather than the
                        // launch failing deep inside git.
                        VStack(alignment: .leading, spacing: 8) {
                            Label(impediment.explanation, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(impediment.remedy)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Work directly in the repository") {
                                Task { await setUsesWorktree(false) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else if plan.usesWorktree {
                        LabeledContent("Branch", value: plan.branch ?? "—")
                        LabeledContent("Worktree") {
                            Text(plan.worktreePath ?? "—")
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                        }
                    } else {
                        // Spec §5: working in place is a supported setup, not a degraded one.
                        Label("The agent works directly in this folder, with no branch and no worktree.",
                              systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let mode = plan.permissionMode {
                        LabeledContent("Permissions", value: mode.rawValue)
                    }
                }

                Section {
                    TextField("Anything to add? (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                        .onSubmit { Task { await setNote(note) } }

                    Toggle("Start working immediately", isOn: startsImmediatelyBinding)
                        .help(plan.startsWorkingImmediately
                            ? "The agent begins as soon as the terminal opens."
                            : "The agent gets the task as context and waits for you.")

                    Text(plan.startsWorkingImmediately
                        ? "The agent will begin on its own: “\(plan.openingMessage ?? "")”"
                        : "The agent will know the task and wait for your first message.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("First message")
                }

                // Spec §8: the user should see exactly what goes to the agent.
                Section {
                    DisclosureGroup("What the agent will be told", isExpanded: $showsContext) {
                        Text(plan.contextMarkdown)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }
                }
            }
            .formStyle(.grouped)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.12))
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                Button("Run Agent") { Task { await confirm() } }
                    .disabled(!plan.isReady || isLaunching)
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
            .background(.bar)
        }
        .frame(width: 560, height: 560)
    }

    private var startsImmediatelyBinding: Binding<Bool> {
        Binding(
            get: { plan.startsWorkingImmediately },
            set: { value in Task { await setStartsImmediately(value) } }
        )
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editedPath = url.path
        Task { await rechoose(url.path) }
    }

    private func text(for warning: WorkingDirectoryResolution.Warning) -> String {
        switch warning {
        case .isHomeDirectory:
            "This is your home folder — an agent here can reach everything in it."
        case .existingSessionsElsewhere(let paths):
            "This task already has sessions in \(paths.joined(separator: ", "))."
        }
    }
}
