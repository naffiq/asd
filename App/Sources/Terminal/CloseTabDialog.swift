import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// Asked when a terminal tab is closed (spec §7).
///
/// The dialog exists because the two outcomes are genuinely different and neither is right every
/// time. Its job is to make that difference obvious: leaving an agent running costs money and
/// keeps working; stopping it does not end the session, only its process.
struct CloseTabDialog: View {
    let session: Session
    let suggestion: TabCloseAction
    let close: (TabCloseAction, _ remember: Bool) async -> Void

    @State private var rememberChoice = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            VStack(alignment: .leading, spacing: Spacing.sm - 2) {
                Text("Close this tab?")
                    .font(Typography.panelTitle)
                    .foregroundStyle(Palette.textPrimary)
                // Invariant §2.1: closing a tab detaches, it does not stop anything. Said here
                // because the two buttons below are the only place that distinction is visible.
                Text("Closing the tab is not stopping the agent — pick which one you mean.")
                    .font(Typography.control)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Spacing.sm + 2) {
                option(
                    .background,
                    title: "Leave it running",
                    detail: "The agent keeps working in the background. You can come back to it any time."
                )
                option(
                    .kill,
                    title: "Stop the agent",
                    // The reassurance that makes this button usable at all.
                    detail: "Its conversation is kept, so the session can be resumed later."
                )
            }

            Toggle("Don't ask again", isOn: $rememberChoice)
                .font(Typography.control)
                .toggleStyle(.checkbox)
                .tint(Palette.accent)
                .help("The choice becomes the default for every tab. Change it in Settings.")

            HStack(spacing: Spacing.sm + 2) {
                Button("Cancel", role: .cancel) {
                    Task { await close(.cancel, false) }
                }
                .buttonStyle(SoftButtonStyle(height: 30))
                .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button(suggestion == .background ? "Leave Running" : "Stop Agent") {
                    Task { await close(suggestion, rememberChoice) }
                }
                .buttonStyle(PrimaryButtonStyle(height: 30))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 440)
        .background(Palette.sidebar)
    }

    /// Each option is a button in its own right, so the suggested one is a shortcut rather than
    /// the only easy path.
    private func option(
        _ action: TabCloseAction,
        title: LocalizedStringKey,
        detail: LocalizedStringKey
    ) -> some View {
        Button {
            Task { await close(action, rememberChoice) }
        } label: {
            HStack(alignment: .top, spacing: Spacing.sm + 2) {
                Image(systemName: action == .background ? "moon.zzz" : "stop.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(action == suggestion ? Palette.accent : Palette.textTertiary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: Spacing.xs - 1) {
                    HStack(spacing: Spacing.sm - 2) {
                        Text(title)
                            .font(Typography.controlEmphasis)
                            .foregroundStyle(Palette.textPrimary)
                        if action == suggestion {
                            MetaChip("suggested", tint: Palette.accentText,
                                     fill: Palette.statusFill(Palette.accent))
                        }
                    }
                    Text(detail)
                        .font(Typography.metadata)
                        .foregroundStyle(Palette.textTertiary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(
                .card,
                radius: .medium,
                stroke: action == suggestion ? Palette.accent.opacity(0.5) : Palette.hairline
            )
        }
        .buttonStyle(.plain)
    }
}
