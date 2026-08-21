import ASDData
import SwiftUI

/// One card on a board.
///
/// M1 shows what exists today: key, title, and a hint of the description. Session badges, branch
/// and cost arrive with the milestones that produce them.
struct TaskCardView: View {
    let task: TaskItem
    let isSelected: Bool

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
