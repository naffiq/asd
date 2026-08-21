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
        VStack(alignment: .leading, spacing: 16) {
            Text("Close this tab?")
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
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
                .help("The choice becomes the default for every tab. Change it in Settings.")

            HStack {
                Button("Cancel", role: .cancel) {
                    Task { await close(.cancel, false) }
                }
                Spacer()
                Button(suggestion == .background ? "Leave Running" : "Stop Agent") {
                    Task { await close(suggestion, rememberChoice) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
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
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: action == .background ? "moon.zzz" : "stop.circle")
                    .foregroundStyle(action == suggestion ? Color.accentColor : .secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.body.weight(.medium))
                        if action == suggestion {
                            Text("Suggested")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.tint.opacity(0.15), in: .capsule)
                        }
                    }
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        action == suggestion ? Color.accentColor.opacity(0.5) : .clear,
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
    }
}
