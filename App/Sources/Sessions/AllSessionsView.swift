import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// Every session across every task, with the controls for managing background ones (spec §10).
///
/// Sorted by who needs you, not by when it started. A list in start order buries the one agent
/// that is stalled under six that are perfectly fine, which is the failure this screen exists to
/// prevent — an agent waiting on a person is an agent costing nothing and doing nothing.
struct AllSessionsView: View {
    let services: AppServices
    let onOpenTerminal: (Session) -> Void

    @State private var model: AllSessionsModel
    @State private var sessionToEnd: Session?
    @State private var sessionToDelete: Session?

    init(services: AppServices, onOpenTerminal: @escaping (Session) -> Void) {
        self.services = services
        self.onOpenTerminal = onOpenTerminal
        _model = State(initialValue: services.makeAllSessionsModel())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl - 4) {
                tiles
                warnings

                if model.sessions.isEmpty && model.hasLoaded {
                    empty
                } else {
                    ForEach(model.groups, id: \.state) { group in
                        SessionGroup(
                            state: group.state,
                            sessions: group.sessions,
                            taskTitle: { model.taskTitle(for: $0) },
                            attach: onOpenTerminal,
                            resume: { session in
                                if let resumed = await model.resume(session) {
                                    onOpenTerminal(resumed)
                                }
                            },
                            stop: { await model.stop($0) },
                            end: { sessionToEnd = $0 },
                            delete: { sessionToDelete = $0 }
                        )
                    }
                }
            }
            .padding(Spacing.xl - 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .surface(.canvas)
        .navigationTitle("All Sessions")
        .navigationSubtitle(subtitle)
        .toolbar {
            Picker("Filter", selection: $model.filter) {
                ForEach(AllSessionsModel.Filter.allCases) { filter in
                    Text("\(filter.title) (\(model.count(for: filter)))").tag(filter)
                }
            }
            .pickerStyle(.menu)
        }
        .task { model.start() }
        // Spec §7: ending is the deliberate "I am done with this", and unlike stopping it cannot
        // be undone by resuming.
        .confirmationDialog(
            "End this session?",
            isPresented: endBinding,
            titleVisibility: .visible,
            presenting: sessionToEnd
        ) { session in
            Button("End Session", role: .destructive) { Task { await model.end(session) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The agent stops and the session is closed. Stopping instead keeps it resumable.")
        }
        .confirmationDialog(
            "Delete this session's record?",
            isPresented: deleteBinding,
            titleVisibility: .visible,
            presenting: sessionToDelete
        ) { session in
            Button("Delete", role: .destructive) { Task { await model.delete(session) } }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            // Spec §13.5: the worktree is where uncommitted work lives, and this is not the
            // place that asks about it.
            Text(session.worktreePath.map {
                "Its history is removed. The worktree at \($0) is left untouched."
            } ?? "Its history is removed.")
        }
    }

    // MARK: - Summary

    /// The four figures worth knowing before reading a single row. Only the first is tinted:
    /// it is the only one that is asking for something.
    private var tiles: some View {
        HStack(spacing: Spacing.md) {
            StatTile(
                title: "Needs you",
                value: "\(model.count(for: .waitingInput))",
                symbol: SessionState.waitingInput.symbolName,
                tint: model.count(for: .waitingInput) > 0 ? Palette.attention : nil
            )
            StatTile(
                title: "Running",
                value: "\(model.count(for: .live))",
                symbol: SessionState.running.symbolName
            )
            StatTile(
                title: "Resumable",
                value: "\(model.count(for: .resumable))",
                symbol: SessionState.resumable.symbolName
            )
            // Real elapsed time from the session records, clipped to today — not an estimate.
            StatTile(title: "Agent time today", value: model.formattedAgentTime())
        }
    }

    @ViewBuilder
    private var warnings: some View {
        if let error = model.lastError {
            SessionNotice(error, tint: Palette.failure, symbol: "exclamationmark.triangle")
        }

        // Spec §7: running agents cost money whether or not anyone is watching them.
        if model.exceedsBackgroundLimit {
            SessionNotice(
                model.backgroundLimitDescription,
                tint: Palette.attention,
                symbol: "exclamationmark.triangle.fill"
            )
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("No sessions yet")
                .font(Typography.panelTitle)
                .foregroundStyle(Palette.textSecondary)
            Text("Run an agent from a task and it will show up here.")
                .font(Typography.cardBody)
                .foregroundStyle(Palette.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.xl)
        .surface(.raised, radius: .large)
    }

    private var subtitle: String {
        let count = model.sessions.count
        return "\(count) session\(count == 1 ? "" : "s")"
    }

    private var endBinding: Binding<Bool> {
        Binding(get: { sessionToEnd != nil }, set: { if !$0 { sessionToEnd = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { sessionToDelete != nil }, set: { if !$0 { sessionToDelete = nil } })
    }
}

// MARK: - Group

/// One state's worth of sessions, under its own heading.
///
/// Everything stalled on a person is drawn as separate cards rather than rows in a box: the
/// visual break is what stops the eye running past them, and there are never many.
private struct SessionGroup: View {
    let state: SessionState
    let sessions: [Session]
    let taskTitle: (Session) -> String?
    let attach: (Session) -> Void
    let resume: (Session) async -> Void
    let stop: (Session) async -> Void
    let end: (Session) -> Void
    let delete: (Session) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                SectionHeader(LocalizedStringKey(heading))
                CountBadge(count: sessions.count)
            }

            if isUrgent {
                VStack(spacing: Spacing.sm) {
                    ForEach(sessions) { session in row(session) }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                        if index > 0 { Hairline() }
                        row(session)
                    }
                }
                .surface(.raised, radius: .medium)
            }
        }
    }

    private func row(_ session: Session) -> some View {
        SessionRow(
            session: session,
            taskTitle: taskTitle(session),
            isUrgent: isUrgent,
            attach: { attach(session) },
            resume: { await resume(session) },
            stop: { await stop(session) },
            end: { end(session) },
            delete: { delete(session) }
        )
    }

    /// The two states where a person is the blocker.
    private var isUrgent: Bool {
        state == .waitingInput || state == .failed
    }

    private var heading: String {
        switch state {
        case .waitingInput: "Waiting on you"
        case .running: "Running"
        case .starting: "Starting"
        case .failed: "Failed"
        case .resumable: "Resumable"
        case .ended: "Closed"
        }
    }
}

// MARK: - Row

private struct SessionRow: View {
    let session: Session
    let taskTitle: String?
    let isUrgent: Bool
    let attach: () -> Void
    let resume: () async -> Void
    let stop: () async -> Void
    let end: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: Spacing.md + 2) {
            StatusChip(state: session.state)
                .frame(width: 108, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                Text(taskTitle ?? session.displayTitle)
                    .font(Typography.cardTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                if session.taskId == nil {
                    // Spec §6: started outside the app, or orphaned by a deleted task.
                    Text("Unattached")
                        .font(Typography.numericSmall)
                        .foregroundStyle(Palette.textQuaternary)
                }
            }
            .frame(width: 190, alignment: .leading)

            // The most useful thing the session can say about itself right now: the question it
            // is stuck on, or the last thing it did.
            Text(detail)
                .font(session.lastMessage == nil ? Typography.numericSmall : Typography.control)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let branch = session.branch {
                Text(branch)
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(width: 118, alignment: .leading)
            } else {
                Spacer().frame(width: 118)
            }

            Text(session.lastActivityAt ?? session.startedAt, style: .relative)
                .font(Typography.numericSmall)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .frame(width: 64, alignment: .trailing)

            actions
        }
        .padding(.horizontal, Spacing.md + 2)
        .padding(.vertical, Spacing.md)
        .modifier(UrgentRowBackground(isUrgent: isUrgent, tint: session.state.tint))
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: Spacing.sm - 2) {
            if session.state.isAttachable {
                Button(session.state == .waitingInput ? "Answer" : "Open", action: attach)
                    .buttonStyle(TintedButtonStyle(tint: session.state.tint, height: 26))
            } else if session.state.isResumable {
                Button(session.state == .failed ? "Retry" : "Resume") { Task { await resume() } }
                    .buttonStyle(TintedButtonStyle(tint: session.state.tint, height: 26))
            }

            Menu {
                if session.state.expectsLiveProcess {
                    // Deliberately worded: this is not the end of anything.
                    Button("Stop Agent (keeps it resumable)") { Task { await stop() } }
                }
                if !session.state.isFinished {
                    Button("End Session…", action: end)
                }
                if let path = session.worktreePath {
                    Button("Reveal Worktree") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
                    }
                }
                Divider()
                Button("Delete Record…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize()
        }
    }

    private var detail: String {
        if let message = session.lastMessage, !message.isEmpty {
            return session.state == .waitingInput ? "“\(message)”" : message
        }
        return session.worktreePath ?? session.displayTitle
    }
}

/// A stalled or failed session gets its own card in its own colour; everything else is a row in
/// a shared box. Emphasis is a budget, and this is what it is spent on.
private struct UrgentRowBackground: ViewModifier {
    let isUrgent: Bool
    let tint: SwiftUI.Color

    func body(content: Content) -> some View {
        if isUrgent {
            content.surface(.card, radius: .medium, stroke: tint.opacity(0.4))
        } else {
            content
        }
    }
}

private struct SessionNotice: View {
    let message: String
    let tint: SwiftUI.Color
    let symbol: String

    init(_ message: String, tint: SwiftUI.Color, symbol: String) {
        self.message = message
        self.tint = tint
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(tint)
            Text(message)
                .font(Typography.control)
                .foregroundStyle(Palette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.md)
        .softCallout(tint)
    }
}
