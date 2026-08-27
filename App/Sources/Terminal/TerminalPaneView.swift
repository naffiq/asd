import ASDApp
import ASDCore
import ASDData
import SwiftTerm
import SwiftUI

/// A live terminal attached to a session.
///
/// Invariant §2.1: this never starts an agent. It runs the attach command the `SessionHost`
/// produced — for tmux, `tmux -L asd attach-session` — so the agent's process belongs to the host
/// and survives this view being torn down.
struct TerminalPaneView: View {
    let session: Session
    let command: ProcessInvocation
    let onDetach: () -> Void
    /// Fires when the attach process ends — the agent exited, or the user detached.
    let onProcessExit: () -> Void

    @State private var exitCode: Int32?

    var body: some View {
        VStack(spacing: 0) {
            header

            if exitCode != nil {
                notice
            } else {
                TerminalRepresentable(command: command) { code in
                    exitCode = code ?? 0
                    onProcessExit()
                }
            }
        }
        .navigationTitle(session.displayTitle)
    }

    private var header: some View {
        HStack(spacing: 10) {
            SessionStateBadge(state: session.state)

            VStack(alignment: .leading, spacing: 1) {
                Text(session.displayTitle)
                    .font(.callout.weight(.medium))
                if let path = session.worktreePath {
                    Text(path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer()

            if let branch = session.branch {
                Label(branch, systemImage: "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// What the attach ending actually meant depends on the session, not on the exit code.
    ///
    /// Detaching leaves the agent running; the agent exiting does not. Saying "still running in
    /// the background" in both cases — which is what this did at first — tells the user something
    /// false exactly when they need the truth.
    @ViewBuilder
    private var notice: some View {
        if session.state.isAttachable {
            ContentUnavailableView {
                Label("Detached", systemImage: "rectangle.portrait.and.arrow.right")
            } description: {
                Text("The agent is still running in the background. Reattach whenever you like.")
            } actions: {
                Button("Reattach") { exitCode = nil }
                Button("Close Tab", action: onDetach)
            }
        } else if session.state.isResumable {
            // Spec §7: no process does not mean gone. The conversation is on disk.
            ContentUnavailableView {
                Label("The agent has stopped", systemImage: "pause.circle")
            } description: {
                Text("Its conversation is kept, so it can be resumed from the task at any time.")
            } actions: {
                Button("Close Tab", action: onDetach)
            }
        } else {
            ContentUnavailableView {
                Label("Session ended", systemImage: "checkmark.circle")
            } description: {
                Text("Nothing is running here any more.")
            } actions: {
                Button("Close Tab", action: onDetach)
            }
        }
    }
}

/// Wraps SwiftTerm's AppKit view and runs one command in it.
private struct TerminalRepresentable: NSViewRepresentable {
    let command: ProcessInvocation
    let onExit: (Int32?) -> Void

    func makeNSView(context: Context) -> ASDTerminalView {
        let view = ASDTerminalView(frame: .zero)
        view.processDelegate = context.coordinator
        // SwiftTerm takes the environment as `KEY=value` strings and replaces the whole
        // environment, so the inherited one has to be merged in explicitly.
        var environment = ProcessInfo.processInfo.environment
        environment.merge(command.environment) { _, override in override }
        // The host's `TERM` wins over the inherited one, and it has to: tmux works out what it
        // may send — synchronized updates, hyperlinks, 24-bit colour — from the client's `TERM`
        // alone, and the app inherits whatever shell started it, which inside tmux is a terminal
        // that is not this one.
        environment["TERM"] = command.environment["TERM"] ?? environment["TERM"] ?? "xterm-256color"

        view.startProcess(
            executable: command.executablePath,
            args: command.arguments,
            environment: environment.map { "\($0.key)=\($0.value)" },
            currentDirectory: command.workingDirectory
        )
        return view
    }

    func updateNSView(_ nsView: ASDTerminalView, context: Context) {
        context.coordinator.onExit = onExit
    }

    static func dismantleNSView(_ nsView: ASDTerminalView, coordinator: Coordinator) {
        // Ends the *attach*, not the agent: the tmux session keeps running without a client.
        coordinator.onExit = { _ in }
        nsView.terminate()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onExit: onExit)
    }

    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        var onExit: (Int32?) -> Void

        init(onExit: @escaping (Int32?) -> Void) {
            self.onExit = onExit
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            onExit(exitCode)
        }
    }
}

/// A coloured dot plus the state's name. The name, symbol and colour come from
/// `SessionState`'s appearance, which the board's chips share — see `SessionStateAppearance`.
struct SessionStateBadge: View {
    let state: SessionState

    var body: some View {
        Label(state.displayName, systemImage: state.symbolName)
            .font(.caption.weight(.medium))
            .foregroundStyle(state.tint)
            .labelStyle(.titleAndIcon)
    }
}
