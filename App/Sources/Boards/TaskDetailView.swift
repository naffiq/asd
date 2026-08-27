import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// The task inspector: what the task is, and — the point of this panel — exactly where an agent
/// for it would open and why (spec §5).
///
/// Three tabs, because the panel answers three different questions and the answers were
/// previously stacked into one scroll nobody reached the bottom of. *Details* is what the task
/// says. *Context* is what an agent for it would see and where it would write. *Activity* is
/// what has already run.
struct TaskDetailView: View {
    let services: AppServices
    /// The session the card speaks for, so the panel's header agrees with the board.
    let highlight: SessionHighlight?
    let onClose: () -> Void
    let onDelete: () async -> Void
    /// Opening a terminal belongs to the window, which owns the tabs.
    let onOpenTerminal: (Session) -> Void

    @State private var model: TaskDetailModel
    @State private var tab = Tab.details
    @State private var title: String
    @State private var description: String
    @State private var overridePath: String
    @State private var isConfirmingDelete = false
    @State private var sessionToStop: Session?
    /// Expanded by default: closed sessions are history worth reading, and the disclosure is
    /// there for the task that has collected dozens of them.
    @State private var showsClosedSessions = true

    enum Tab: Hashable {
        case details
        case context
        case activity
    }

    init(
        services: AppServices,
        task: TaskItem,
        highlight: SessionHighlight?,
        onClose: @escaping () -> Void,
        onDelete: @escaping () async -> Void,
        onOpenTerminal: @escaping (Session) -> Void
    ) {
        self.services = services
        self.highlight = highlight
        self.onClose = onClose
        self.onDelete = onDelete
        self.onOpenTerminal = onOpenTerminal
        _model = State(initialValue: services.makeTaskDetailModel(for: task))
        _title = State(initialValue: task.title)
        _description = State(initialValue: task.description ?? "")
        _overridePath = State(initialValue: task.workingDirOverride ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline(color: Palette.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    titleBlock

                    switch tab {
                    case .details: detailsTab
                    case .context: contextTab
                    case .activity: activityTab
                    }

                    if let error = model.lastError {
                        InspectorNotice(error, tint: Palette.failure)
                    }
                }
                .padding(Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            footer
        }
        .surface(.chrome)
        .navigationTitle(model.task.title)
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
            // Sessions are the valuable history and they are not the board's to throw away.
            Text("This cannot be undone. The sessions that ran on it are kept.")
        }
        // Spec §7: stopping is not ending, and the message has to say so or nobody presses it.
        .confirmationDialog(
            "Stop this agent?",
            isPresented: stopBinding,
            titleVisibility: .visible,
            presenting: sessionToStop
        ) { session in
            Button("Stop Agent") { Task { await model.stopAgent(session) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The process ends. The conversation stays on disk and Resume picks it back up.")
        }
    }

    // MARK: - Chrome

    /// Key, state, and the way out. The state chip is the same one the card carries, so the
    /// panel and the board never disagree about what this task's agent is doing.
    private var header: some View {
        HStack(spacing: Spacing.sm + 2) {
            if let key = model.task.displayKey {
                Text(key)
                    .font(Typography.codeSmall)
                    .foregroundStyle(Palette.textTertiary)
            }

            if let highlight {
                StatusChip(state: highlight.state, size: .medium)
                Text(highlight.since, style: .relative)
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textTertiary)
            .help("Close the inspector")
        }
        .padding(.horizontal, Spacing.lg)
        .frame(height: 44)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            if model.isEditable {
                TextField("Title", text: $title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Typography.panelTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .onSubmit { Task { await model.setTitle(title) } }
            } else {
                Text(model.task.title)
                    .font(Typography.panelTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SegmentedTabs(
                options: [
                    (Tab.details, "Details"),
                    (Tab.context, "Context"),
                    (Tab.activity, "Activity"),
                ],
                selection: $tab
            )
        }
    }

    /// The one action the panel exists for, plus the way to call the agent off.
    private var footer: some View {
        HStack(spacing: Spacing.sm) {
            if model.canStopAgent, let live = model.activeSessions.first(where: {
                $0.state.expectsLiveProcess
            }) {
                Button("Stop") { sessionToStop = live }
                    .buttonStyle(SoftButtonStyle(height: 30))
                    .help("Ends the process and leaves the session resumable")
            }

            Spacer(minLength: 0)

            if let attachable = model.activeSessions.first(where: { $0.state.isAttachable }) {
                Button {
                    onOpenTerminal(attachable)
                } label: {
                    HStack(spacing: Spacing.sm - 1) {
                        Text("Open Session")
                        Keycap("⌘⏎", onAccent: true)
                    }
                }
                .buttonStyle(PrimaryButtonStyle(height: 30))
                .keyboardShortcut(.return, modifiers: .command)
            } else if model.isEditable {
                Button {
                    Task { await model.prepareLaunch() }
                } label: {
                    HStack(spacing: Spacing.sm - 1) {
                        Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                        Text("Run Agent")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(height: 30))
                .disabled(!model.canRunAgent || model.isLaunching)
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .surface(.chrome)
        .overlay(alignment: .top) { Hairline(color: Palette.hairline) }
    }

    // MARK: - Details

    @ViewBuilder
    private var detailsTab: some View {
        // Spec §9: a mirrored task is read-only end to end. The editing controls are absent,
        // not disabled — a greyed-out field still invites the attempt.
        if model.isEditable {
            InspectorSection("Description") {
                TextField("What needs doing?", text: $description, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Typography.cardBody)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(3...12)
                    .padding(Spacing.md)
                    .surface(.sunken, radius: .medium)
                    .onSubmit { Task { await model.setDescription(description) } }
            }
        } else {
            InspectorSection("Mirrored from Jira") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    if let description = model.task.description, !description.isEmpty {
                        Text(description)
                            .font(Typography.cardBody)
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let url = model.task.externalUrl.flatMap(URL.init(string:)) {
                        Link(destination: url) {
                            Text("Open \(model.task.displayKey ?? "in Jira")")
                                .font(Typography.controlEmphasis)
                                .foregroundStyle(Palette.accent)
                        }
                    }
                    Text("Edit it there; this copy follows.")
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.md)
                .surface(.card, radius: .medium)
            }
        }

        if !model.boards.isEmpty {
            InspectorSection("On boards") {
                InspectorBox {
                    ForEach(Array(model.boards.enumerated()), id: \.element.id) { index, board in
                        if index > 0 { Hairline() }
                        HStack(spacing: Spacing.sm + 1) {
                            Image(systemName: board.isReadOnly
                                ? "arrow.triangle.merge" : "square.stack")
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.textTertiary)
                            Text(board.title)
                                .font(Typography.cardBody)
                                .foregroundStyle(Palette.textSecondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Spacing.md - 2)
                        .padding(.vertical, Spacing.sm)
                    }
                }
            }
        }

        // A mirrored task is not the app's to delete: it belongs to Jira, and the next sync
        // would bring it straight back.
        if model.isEditable {
            Button("Delete Task…") { isConfirmingDelete = true }
                .buttonStyle(GhostButtonStyle(tint: Palette.failure))
        }
    }

    // MARK: - Context

    /// What an agent for this task would see, and where it would put what it wrote.
    ///
    /// The design shows a token budget here too. That is deliberately absent: the app has no
    /// source for those figures until the transcript is parsed (M6), and a made-up percentage on
    /// this panel is worse than no percentage at all.
    @ViewBuilder
    private var contextTab: some View {
        InspectorSection("Where an agent would open") {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                WorkingDirectoryRow(outcome: model.workingDirectory)
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surface(.sunken, radius: .medium)

                if model.isEditable {
                    Picker("Workspace", selection: workspaceBinding) {
                        Text("Not set").tag(String?.none)
                        ForEach(model.workspaces) { workspace in
                            Text(workspace.name).tag(String?.some(workspace.id))
                        }
                    }
                    .font(Typography.control)
                    .controlSize(.small)

                    HStack(spacing: Spacing.sm) {
                        TextField("Exact path (optional)", text: $overridePath)
                            .textFieldStyle(.plain)
                            .font(Typography.codeSmall)
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.horizontal, Spacing.sm + 2)
                            .frame(height: 28)
                            .surface(.sunken, radius: .small)
                            .onSubmit {
                                Task { await model.setWorkingDirectoryOverride(overridePath) }
                            }
                        Button("Choose…", action: chooseFolder)
                            .buttonStyle(SoftButtonStyle())
                    }
                }
            }
        }

        // Spec §5: where the work lands is as much a part of "what will happen" as where it
        // opens, and it is the thing people check before they trust a card.
        if let highlight, let branch = highlight.branch {
            InspectorSection("Where it writes") {
                WorktreeCard(
                    branch: branch,
                    path: model.activeSessions.first { $0.id == highlight.id }?.worktreePath
                        ?? model.sessions.first { $0.id == highlight.id }?.worktreePath
                )
            }
        }
    }

    // MARK: - Activity

    /// Spec §10: the session list is the point of this panel. Split, because the one thing a
    /// person looks for is what they can still attach to or resume — and on a task worked on for
    /// a week that would otherwise sit under a pile of history.
    @ViewBuilder
    private var activityTab: some View {
        if model.sessions.isEmpty {
            InspectorEmpty("No sessions yet. Run an agent and its history collects here.")
        }

        if !model.activeSessions.isEmpty {
            InspectorSection("Active · \(model.activeSessions.count)") {
                InspectorBox {
                    ForEach(Array(model.activeSessions.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { Hairline() }
                        SessionRow(
                            session: s,
                            open: { onOpenTerminal(s) },
                            resume: {
                                if let resumed = await model.resume(s) {
                                    onOpenTerminal(resumed)
                                }
                            }
                        )
                    }
                }
            }
        } else if !model.sessions.isEmpty {
            // Every session here has been ended. Saying so beats a blank space, which reads as
            // "the history was lost" when it is only further down.
            InspectorEmpty("Nothing running. The closed sessions are kept below.")
        }

        if !model.closedSessions.isEmpty {
            InspectorSection("Closed · \(model.closedSessions.count)") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    DisclosureGroup(isExpanded: $showsClosedSessions) {
                        InspectorBox {
                            ForEach(
                                Array(model.closedSessions.enumerated()),
                                id: \.element.id
                            ) { i, s in
                                if i > 0 { Hairline() }
                                SessionRow(
                                    session: s,
                                    open: { onOpenTerminal(s) },
                                    resume: {
                                        if let resumed = await model.resume(s) {
                                            onOpenTerminal(resumed)
                                        }
                                    }
                                )
                            }
                        }
                        .padding(.top, Spacing.sm)
                    } label: {
                        Text("Show history")
                            .font(Typography.control)
                            .foregroundStyle(Palette.textTertiary)
                    }

                    // Spec §7: these are the only ones that really are over. Stopping an agent
                    // never lands a session here.
                    Text("Ended deliberately. Their history is kept, but they cannot be resumed.")
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Plumbing

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { model.pendingLaunch != nil },
            set: { if !$0 { model.cancelLaunch() } }
        )
    }

    private var stopBinding: Binding<Bool> {
        Binding(get: { sessionToStop != nil }, set: { if !$0 { sessionToStop = nil } })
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

// MARK: - Panel furniture

/// A titled block in the inspector. One rule, one gap, everywhere.
private struct InspectorSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A group of rows in one box, hairlines between them rather than a gap.
private struct InspectorBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(.sunken, radius: .medium)
    }
}

private struct InspectorEmpty: View {
    let message: LocalizedStringKey

    init(_ message: LocalizedStringKey) { self.message = message }

    var body: some View {
        Text(message)
            .font(Typography.cardBody)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct InspectorNotice: View {
    let message: String
    let tint: SwiftUI.Color

    init(_ message: String, tint: SwiftUI.Color) {
        self.message = message
        self.tint = tint
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(tint)
            Text(message)
                .font(Typography.metadata)
                .foregroundStyle(Palette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.md - 2)
        .softCallout(tint)
    }
}

/// Where the work lands: the branch, the worktree, and whether it is isolated at all.
private struct WorktreeCard: View {
    let branch: String
    let path: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm + 2) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textTertiary)
                Text(branch)
                    .font(Typography.code.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                Spacer(minLength: Spacing.sm)
                StatusChip(
                    symbol: path == nil ? "exclamationmark" : "checkmark",
                    title: path == nil ? "in place" : "isolated",
                    tint: path == nil ? Palette.attention : Palette.running
                )
            }

            if let path {
                Text(path)
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textTertiary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.head)
            } else {
                // Spec §5: working in place is a supported setup, not a degraded one — but it
                // is the one where an agent's edits land in the repository the user is in.
                Text("The agent works directly in the repository, with no worktree.")
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.md)
        .surface(.card, radius: .medium)
    }
}

/// Shows the resolved path, where it came from, and anything worth knowing about it.
private struct WorkingDirectoryRow: View {
    let outcome: WorkingDirectoryOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm - 2) {
            switch outcome {
            case .resolved(let resolution):
                Text(resolution.path)
                    .font(Typography.codeSmall)
                    .foregroundStyle(Palette.textPrimary)
                    .textSelection(.enabled)
                Text(resolution.provenance)
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textTertiary)
                ForEach(Array(resolution.warnings.enumerated()), id: \.offset) { _, warning in
                    Label(text(for: warning), systemImage: "exclamationmark.triangle.fill")
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .needsUserChoice:
                // Spec §13.13: never quietly substitute the home directory.
                Label(
                    "No folder set — you will be asked before an agent starts.",
                    systemImage: "questionmark.folder"
                )
                .font(Typography.metadata)
                .foregroundStyle(Palette.textTertiary)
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
        HStack(spacing: Spacing.sm + 2) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(spacing: Spacing.sm - 2) {
                    StatusChip(state: session.state)
                    if let branch = session.branch {
                        Text(branch)
                            .font(Typography.numericSmall)
                            .foregroundStyle(Palette.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                timestamp
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textQuaternary)

                // Spec §10: the last thing the agent said, so a closed session can be read
                // without attaching to anything. The `SessionEnd` hook carries it.
                if let message = session.lastMessage, !message.isEmpty {
                    Text(message)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Spec §7: a session with no process is not gone — it is resumable, and saying so
            // here is what keeps "Stop" from feeling final. A closed one offers neither, which
            // is the whole difference between the two groups.
            if session.state.isAttachable {
                Button("Attach", action: open)
                    .buttonStyle(TintedButtonStyle(tint: Palette.accent, height: 24))
            } else if session.state.isResumable {
                Button("Resume") { Task { await resume() } }
                    .buttonStyle(TintedButtonStyle(tint: Palette.review, height: 24))
            }
        }
        .padding(.horizontal, Spacing.md - 2)
        .padding(.vertical, Spacing.sm + 1)
    }

    /// The time that means something for this row: when a closed session finished, and when a
    /// live one last did anything. A closed session's start time answers nobody's question.
    @ViewBuilder
    private var timestamp: some View {
        if session.state.isFinished, let endedAt = session.endedAt {
            Text("Closed \(Text(endedAt, style: .relative)) ago")
        } else if let lastActivityAt = session.lastActivityAt {
            Text("Last activity \(Text(lastActivityAt, style: .relative)) ago")
        } else {
            Text("Started \(Text(session.startedAt, style: .relative)) ago")
        }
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
        SheetFrame(
            title: "Run an agent",
            explanation: "It opens where this says it opens, with the context below and nothing else.",
            confirmTitle: "Run Agent",
            isConfirmEnabled: plan.isReady && !isLaunching,
            error: error,
            cancel: cancel,
            confirm: confirm
        ) {
            SheetField("Working directory") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack(spacing: Spacing.sm) {
                        TextField("Path", text: $editedPath)
                            .textFieldStyle(.plain)
                            .font(Typography.codeSmall)
                            .foregroundStyle(Palette.textPrimary)
                            .padding(.horizontal, Spacing.sm + 2)
                            .frame(height: 30)
                            .surface(.sunken, radius: .small)
                            .onSubmit { Task { await rechoose(editedPath) } }
                        Button("Choose…", action: chooseFolder)
                            .buttonStyle(SoftButtonStyle(height: 30))
                    }

                    if let resolution = plan.directory.resolution {
                        Text(resolution.provenance)
                            .font(Typography.metadata)
                            .foregroundStyle(Palette.textTertiary)
                        ForEach(Array(resolution.warnings.enumerated()), id: \.offset) { _, w in
                            Label(text(for: w), systemImage: "exclamationmark.triangle.fill")
                                .font(Typography.metadata)
                                .foregroundStyle(Palette.attention)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Label(
                            "No folder is configured. Pick one to continue.",
                            systemImage: "questionmark.folder"
                        )
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                    }
                }
            }

            SheetField("What will happen") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    if let impediment = plan.impediment {
                        // Caught while planning, so the way out is offered here rather than the
                        // launch failing deep inside git.
                        Label(impediment.explanation, systemImage: "exclamationmark.triangle.fill")
                            .font(Typography.cardBody)
                            .foregroundStyle(Palette.attention)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(impediment.remedy)
                            .font(Typography.metadata)
                            .foregroundStyle(Palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Work directly in the repository") {
                            Task { await setUsesWorktree(false) }
                        }
                        .buttonStyle(SoftButtonStyle())
                    } else if plan.usesWorktree {
                        SheetFact("Branch", value: plan.branch ?? "—")
                        SheetFact("Worktree", value: plan.worktreePath ?? "—")
                    } else {
                        // Spec §5: working in place is a supported setup, not a degraded one.
                        Text("The agent works directly in this folder, with no branch and no worktree.")
                            .font(Typography.cardBody)
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let mode = plan.permissionMode {
                        SheetFact("Permissions", value: mode.rawValue)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.md)
                .surface(.card, radius: .medium)
            }

            SheetField("First message") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    TextField("Anything to add? (optional)", text: $note, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Typography.cardBody)
                        .lineLimit(1...3)
                        .padding(Spacing.sm + 2)
                        .surface(.sunken, radius: .small)
                        .onSubmit { Task { await setNote(note) } }

                    SettingRow(
                        title: "Start working immediately",
                        explanation: plan.startsWorkingImmediately
                            ? "The agent begins as soon as the terminal opens."
                            : "The agent gets the task as context and waits for you.",
                        isOn: startsImmediatelyBinding
                    )
                }
            }

            // Spec §8: the user should see exactly what goes to the agent.
            SheetField("What the agent will be told") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    DisclosureGroup(isExpanded: $showsContext) {
                        Text(plan.contextMarkdown)
                            .font(Typography.codeSmall)
                            .foregroundStyle(Palette.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Spacing.md)
                            .surface(.sunken, radius: .small)
                            .padding(.top, Spacing.sm)
                    } label: {
                        Text("Show the whole prompt")
                            .font(Typography.control)
                            .foregroundStyle(Palette.textTertiary)
                    }
                }
            }
        }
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
