import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// One card on a board.
///
/// Spec §10: key, title, a hint of the description, and a chip per session state so the board
/// says what its agents are doing without anybody opening a card. Branch and cost arrive with
/// the milestones that produce them.
struct TaskCardView: View {
    let task: TaskItem
    let isSelected: Bool
    /// One per state this task has sessions in, most urgent first.
    let sessions: [SessionTally]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let key = task.displayKey {
                Text(key)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(task.title)
                .font(.body)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let description = task.description, !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !sessions.isEmpty {
                HStack(spacing: 4) {
                    ForEach(sessions) { tally in
                        SessionChip(tally: tally)
                    }
                }
                .padding(.top, 1)
            }

            if task.workspaceId != nil || task.workingDirOverride != nil {
                Label(
                    task.workingDirOverride.map { ($0 as NSString).lastPathComponent } ?? "workspace",
                    systemImage: "folder"
                )
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
        }
        .contentShape(.rect)
    }
}

// MARK: - Session chip

/// A count in the state's own colour (spec §10).
///
/// The symbol carries the same meaning as the colour on purpose: a chip that is only a coloured
/// number tells someone who cannot separate green from orange nothing at all.
private struct SessionChip: View {
    let tally: SessionTally

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: tally.state.symbolName)
                .imageScale(.small)
            Text("\(tally.count)")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tally.state.tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tally.state.tint.opacity(0.15), in: .capsule)
        .help("\(tally.count) \(tally.state.displayName)")
        .accessibilityLabel("\(tally.count) \(tally.state.displayName)")
    }
}
