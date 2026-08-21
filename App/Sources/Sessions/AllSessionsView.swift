import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// Every session across every task, with the controls for managing background ones (spec §10).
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
        Group {
            if model.sessions.isEmpty && model.hasLoaded {
                ContentUnavailableView(
                    "No sessions yet",
                    systemImage: "terminal",
                    description: Text("Run an agent from a task and it will show up here.")
                )
            } else {
                List {
                    if let error = model.lastError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .listRowBackground(Color.red.opacity(0.08))
                    }

                    if model.exceedsBackgroundLimit {
                        Label(model.backgroundLimitDescription, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .listRowBackground(Color.orange.opacity(0.08))
                    }

                    ForEach(model.filtered) { session in
                        SessionRow(
                            session: session,
                            taskTitle: model.taskTitle(for: session),
                            attach: { onOpenTerminal(session) },
                            resume: {
                                if let resumed = await model.resume(session) {
                                    onOpenTerminal(resumed)
                                }
                            },
                            stop: { await model.stop(session) },
                            end: { sessionToEnd = session },
                            delete: { sessionToDelete = session }
                        )
                    }
                }
            }
        }
        .navigationTitle("All Sessions")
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

    private var endBinding: Binding<Bool> {
        Binding(get: { sessionToEnd != nil }, set: { if !$0 { sessionToEnd = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { sessionToDelete != nil }, set: { if !$0 { sessionToDelete = nil } })
    }
}

private struct SessionRow: View {
    let session: Session
    let taskTitle: String?
    let attach: () -> Void
    let resume: () async -> Void
    let stop: () async -> Void
    let end: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    SessionStateBadge(state: session.state)
                    if session.taskId == nil {
                        // Spec §6: started outside the app, or orphaned by a deleted task.
                        Text("Unattached")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: .capsule)
                    }
                }

                Text(taskTitle ?? session.displayTitle)
                    .font(.body.weight(.medium))

                HStack(spacing: 10) {
                    if let branch = session.branch {
                        Label(branch, systemImage: "arrow.triangle.branch")
                    }
                    Text(session.lastActivityAt ?? session.startedAt, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if session.state.isAttachable {
                Button("Attach", action: attach)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if session.state.isResumable {
                Button("Resume") { Task { await resume() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 4)
    }
}
