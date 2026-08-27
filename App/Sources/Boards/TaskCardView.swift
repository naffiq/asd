import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// One card on a board.
///
/// Spec §10: key, title, and enough about the agent that the board says what its agents are
/// doing without anybody opening a card. The design's rule for this card is that it answers two
/// questions and no more — *what is this*, and *what is its agent doing right now*. Everything
/// else belongs in the inspector, which is one click away and has room.
///
/// The card is emphatic only when its session is: a running card gets a ring, a stalled one gets
/// a ring and the quote of what it asked. A board where every card glows says nothing.
struct TaskCardView: View {
    let task: TaskItem
    let isSelected: Bool
    /// One per state this task has sessions in, most urgent first.
    let sessions: [SessionTally]
    /// The session the card speaks for. Nil for a task nothing has run on.
    let highlight: SessionHighlight?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(task.title)
                .font(Typography.cardTitle)
                .foregroundStyle(Palette.textPrimary)
                .lineSpacing(1)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let description = task.description, !description.isEmpty {
                Text(description)
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !tags.isEmpty {
                // Wraps rather than truncating: a branch name cut in half is not a branch name.
                FlowLayout(spacing: Spacing.xs + 1) {
                    ForEach(tags) { tag in
                        MetaChip(tag.text, symbol: tag.symbol)
                    }
                }
            }

            // The question the agent is stuck on, verbatim. Spec §10: it arrives on the hook, so
            // reading it costs nobody a terminal — and a card that only says "waiting" makes
            // everyone open one to find out what for.
            if let quote = pendingQuestion {
                Text(quote)
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(3)
                    .lineSpacing(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.sm + 1)
                    .padding(.vertical, Spacing.sm)
                    .softCallout(Palette.attention, radius: .small)
            }

            if highlight != nil || !sessions.isEmpty {
                statusLine
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.card, radius: .medium, stroke: border)
        // The glow, not a thicker border: a border that grows moves everything beside it by a
        // point every time a session changes state.
        .background {
            if let emphasis = highlight?.state.boardEmphasis, !isSelected {
                Radius.medium.shape
                    .fill(emphasis.opacity(0.08))
                    .padding(-3)
            }
        }
        .opacity(highlight?.state == .ended && sessions.count == 1 ? 0.65 : 1)
        .contentShape(.rect)
    }

    // MARK: - Parts

    /// State on the left, how long it has been that way on the right. The chips for a task's
    /// other sessions sit between them — history the card mentions but does not dwell on.
    private var statusLine: some View {
        HStack(spacing: Spacing.sm - 2) {
            if let highlight {
                StatusChip(state: highlight.state)
            }

            ForEach(otherStates) { tally in
                TallyChip(tally: tally)
            }

            Spacer(minLength: Spacing.xs)

            if let highlight {
                Text(highlight.since, style: .relative)
                    .font(Typography.numericSmall)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
            }
        }
    }

    /// Only the states the headline chip is not already saying. Showing "Running" twice — once
    /// as the state and once as a count of one — is how a card runs out of width.
    private var otherStates: [SessionTally] {
        sessions.filter { $0.state != highlight?.state || $0.count > 1 }
    }

    private var pendingQuestion: String? {
        guard highlight?.state == .waitingInput,
              let message = highlight?.lastMessage,
              !message.isEmpty else { return nil }
        return "“\(message)”"
    }

    /// The neutral facts: which issue this is, which branch its agent is on, where it opens.
    private var tags: [Tag] {
        var tags: [Tag] = []
        if let key = task.displayKey {
            tags.append(Tag(id: "key", symbol: nil, text: key))
        }
        if let branch = highlight?.branch {
            tags.append(Tag(id: "branch", symbol: "arrow.triangle.branch", text: branch))
        }
        if let override = task.workingDirOverride {
            tags.append(Tag(
                id: "dir",
                symbol: "folder",
                text: (override as NSString).lastPathComponent
            ))
        } else if task.workspaceId != nil {
            tags.append(Tag(id: "dir", symbol: "folder", text: "workspace"))
        }
        return tags
    }

    /// Selection wins over state: the ring says "this is the card the inspector is showing", and
    /// two rings on one card is a card with no border at all.
    private var border: SwiftUI.Color {
        if isSelected { return Palette.accent }
        if let emphasis = highlight?.state.boardEmphasis { return emphasis.opacity(0.4) }
        return Palette.hairline
    }

    private struct Tag: Identifiable {
        let id: String
        let symbol: String?
        let text: String
    }
}

// MARK: - Session chip

/// A count in the state's own colour (spec §10).
///
/// The symbol carries the same meaning as the colour on purpose: a chip that is only a coloured
/// number tells someone who cannot separate green from orange nothing at all.
private struct TallyChip: View {
    let tally: SessionTally

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: tally.state.symbolName)
                .font(.system(size: 8, weight: .bold))
            Text("\(tally.count)")
        }
        .font(Typography.numericSmall)
        .foregroundStyle(tally.state.tint)
        .padding(.horizontal, Spacing.xs + 1)
        .frame(height: 18)
        .background(Palette.statusFill(tally.state.tint), in: Radius.small.shape)
        .help("\(tally.count) \(tally.state.displayName)")
        .accessibilityLabel("\(tally.count) \(tally.state.displayName)")
    }
}

// MARK: - Flow layout

/// Chips that wrap onto the next line instead of being clipped.
///
/// `HStack` cannot do this and `LazyVGrid` needs a fixed column count, which a row of tags whose
/// widths depend on a branch name does not have.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = layout(subviews: subviews, in: width)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var y = bounds.minY
        for row in layout(subviews: subviews, in: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layout(subviews: Subviews, in width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty
                ? size.width
                : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
