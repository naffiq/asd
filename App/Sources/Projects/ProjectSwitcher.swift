import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// The one control that changes what the whole window is looking at.
///
/// Sits above the sidebar rather than inside it: it is not a place to navigate to, it is the
/// frame everything below is drawn in, and a row in a list would read as just another destination.
struct ProjectSwitcher: View {
    let scope: ProjectScopeModel
    let select: (String) -> Void
    let newProject: () -> Void
    let openOverview: () -> Void

    @State private var isHovering = false

    var body: some View {
        Menu {
            Section("Switch Project") {
                ForEach(scope.summaries) { summary in
                    Button {
                        select(summary.id)
                    } label: {
                        // A checkmark, not a highlight: menus lose the highlight the moment the
                        // pointer moves, and then nothing says which project you are in.
                        Label(
                            "\(summary.project.title)  ·  \(counts(summary))",
                            systemImage: summary.id == scope.selectedProjectID
                                ? "checkmark" : "shippingbox"
                        )
                    }
                }
            }

            Divider()

            Button("New Project…", action: newProject)
            Button("Project Settings…", action: openOverview)
        } label: {
            HStack(alignment: .center, spacing: Spacing.sm + 2) {
                // A colour swatch, not initials: the name itself is right next to it, and an
                // abbreviation of a word you can already read is noise.
                ProjectSwatch(id: scope.selectedProjectID ?? title, size: 22)

                VStack(alignment: .leading, spacing: 1) {
                    // The whole name, wrapped rather than truncated. Two projects often differ
                    // only in their last word, and "Emdey Pre-Or…" tells you nothing.
                    Text(title)
                        .font(Typography.cardTitle)
                        .foregroundStyle(Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(Typography.numericSmall)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: Spacing.xs)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.textQuaternary)
            }
            .padding(.horizontal, Spacing.sm + 2)
            .padding(.vertical, Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovering ? Palette.controlFillHover : Palette.controlFill,
                in: Radius.small.shape
            )
            .overlay { Radius.small.shape.strokeBorder(Palette.hairline, lineWidth: 1) }
            .contentShape(Radius.small.shape)
        }
        // The chip *is* the button; the system chrome would draw a second border around it.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { isHovering = $0 }
        .padding(.horizontal, Spacing.sm + 2)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.sm - 2)
    }

    private var title: String {
        scope.current?.title ?? "…"
    }

    private var subtitle: String {
        guard let summary = scope.currentSummary else { return "Loading" }
        if let text = summary.project.summary, !text.isEmpty { return text }
        return counts(summary)
    }

    private func counts(_ summary: ProjectSummary) -> String {
        let boards = "\(summary.boardCount) board\(summary.boardCount == 1 ? "" : "s")"
        let notes = "\(summary.noteCount) note\(summary.noteCount == 1 ? "" : "s")"
        return "\(boards) · \(notes)"
    }
}

/// A project's colour, as a plain rounded square.
///
/// The colour comes from `Accent`, which hashes deterministically — Swift's own hashing is seeded
/// per process, so a project drawn with it would change colour on every launch.
struct ProjectSwatch: View {
    /// What the colour is derived from — the project's id, so a rename never recolours it.
    let id: String
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(gradient)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
    }

    private var gradient: LinearGradient {
        let base = Palette.projectAccents[
            Accent.index(for: id, among: Palette.projectAccents.count)
        ]
        return LinearGradient(
            colors: [base, base.opacity(0.72)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
