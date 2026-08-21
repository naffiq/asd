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
            HStack(alignment: .top, spacing: 10) {
                // A colour swatch, not initials: the name itself is right next to it, and an
                // abbreviation of a word you can already read is noise.
                ProjectSwatch(id: scope.selectedProjectID ?? title, size: 20)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    // The whole name, wrapped rather than truncated. Two projects often differ
                    // only in their last word, and "Emdey Pre-Or…" tells you nothing.
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 3)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isHovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        // The chip *is* the button; the system chrome would draw a second border around it.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { isHovering = $0 }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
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
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(gradient)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
    }

    private var gradient: LinearGradient {
        let base = Self.palette[Accent.index(for: id, among: Self.palette.count)]
        return LinearGradient(
            colors: [base.opacity(0.95), base.opacity(0.7)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Chosen to read clearly in both appearances.
    private static let palette: [SwiftUI.Color] = [
        .indigo, .teal, .orange, .pink, .purple, .green, .blue, .brown,
    ]
}
