import ASDApp
import ASDData
import SwiftUI

/// Every Jira account the app knows about (spec §10).
///
/// The point of the screen: a revoked token breaks every board on a connection at once, so it is
/// shown — and fixed — here, in one place, rather than repeated on each board.
struct JiraConnectionsView: View {
    let services: AppServices

    @State private var connections: [JiraConnection] = []
    @State private var boardCounts: [String: Int] = [:]
    @State private var connectionToRemove: JiraConnection?
    @State private var affectedBoards: [Board] = []

    var body: some View {
        Group {
            if connections.isEmpty {
                ContentUnavailableView(
                    "No Jira connections",
                    systemImage: "arrow.triangle.merge",
                    description: Text("Add a mirrored board and a connection is created with it.")
                )
            } else {
                List(connections) { connection in
                    ConnectionRow(
                        connection: connection,
                        boardCount: boardCounts[connection.id] ?? 0,
                        remove: { Task { await beginRemoving(connection) } }
                    )
                }
            }
        }
        .navigationTitle("Jira Connections")
        .task { await reload() }
        .confirmationDialog(
            "Remove the connection to \(connectionToRemove?.siteUrl ?? "")?",
            isPresented: removalBinding,
            titleVisibility: .visible,
            presenting: connectionToRemove
        ) { connection in
            Button("Remove Connection", role: .destructive) {
                Task {
                    try? await services.jiraConnections.delete(id: connection.id)
                    try? services.jiraCredentials.delete(reference: connection.keychainRef)
                    await reload()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            // Spec §10: removing a connection needs explicit confirmation with the boards it
            // affects listed — and the tasks and their sessions are not deleted.
            Text(removalExplanation)
        }
    }

    private var removalExplanation: String {
        let boards = affectedBoards.map(\.title).joined(separator: ", ")
        let affected = affectedBoards.isEmpty
            ? "No boards use it."
            : "These boards stop syncing: \(boards)."
        return "\(affected) Their tasks and sessions are kept. The token is removed from your Keychain."
    }

    private var removalBinding: Binding<Bool> {
        Binding(
            get: { connectionToRemove != nil },
            set: { if !$0 { connectionToRemove = nil } }
        )
    }

    private func beginRemoving(_ connection: JiraConnection) async {
        affectedBoards = (try? await services.jiraConnections.boards(usingConnection: connection.id)) ?? []
        connectionToRemove = connection
    }

    private func reload() async {
        connections = (try? await services.jiraConnections.all()) ?? []
        var counts: [String: Int] = [:]
        for connection in connections {
            counts[connection.id] =
                (try? await services.jiraConnections.boards(usingConnection: connection.id).count) ?? 0
        }
        boardCounts = counts
    }
}

private struct ConnectionRow: View {
    let connection: JiraConnection
    let boardCount: Int
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            statusIcon

            VStack(alignment: .leading, spacing: 2) {
                Text(connection.label)
                    .font(Typography.cardTitle)
                    .foregroundStyle(Palette.textPrimary)
                // Spec §9: with several connections, who you are signed in as is the only quick
                // way to tell them apart.
                Text(connection.accountDescription)
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textTertiary)
                Text("^[\(boardCount) board](inflect: true)")
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textQuaternary)
            }

            Spacer()

            if connection.status != .ok {
                Text(statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }

            Menu {
                Button("Open in Browser") {
                    if let url = URL(string: connection.siteUrl) { NSWorkspace.shared.open(url) }
                }
                Divider()
                Button("Remove…", role: .destructive, action: remove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, Spacing.xs)
    }

    private var statusIcon: some View {
        Image(systemName: connection.status == .ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(connection.status == .ok ? Color.green : .orange)
            .frame(width: 20)
    }

    private var statusText: String {
        switch connection.status {
        case .ok: ""
        case .authFailed: "Token rejected"
        case .unreachable: "Unreachable"
        }
    }
}
