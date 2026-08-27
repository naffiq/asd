import ASDApp
import ASDCore
import SwiftUI

/// The setup checklist. Spec §10: every row states what it found and offers a way to fix it.
///
/// The design's rule for this screen is that it fails early rather than politely — the CLI is
/// checked before anything is asked of the user, and a check that failed says what to do about
/// it on the row itself, not in a help article.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    /// Shown here because the alternative — session states that silently never change — reads
    /// as the app being broken rather than as the hooks not being installed.
    let hooks: HookService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                hero
                hookStatus

                VStack(alignment: .leading, spacing: Spacing.sm) {
                    SectionHeader("Environment")
                    VStack(spacing: 0) {
                        ForEach(Array(model.entries.enumerated()), id: \.element.id) { i, entry in
                            if i > 0 { Hairline() }
                            CheckRow(
                                entry: entry,
                                isFixing: model.runningRemedyID == entry.id,
                                failure: model.remedyFailures[entry.id],
                                fix: { Task { await model.applyRemedy(for: entry.id) } }
                            )
                        }
                    }
                    .surface(.raised, radius: .large)
                }
            }
            .padding(Spacing.xxl)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .surface(.canvas)
        .navigationTitle("Setup")
        .toolbar {
            Button {
                Task { await model.refresh() }
            } label: {
                Label("Re-check", systemImage: "arrow.clockwise")
            }
            .disabled(model.isChecking)
        }
    }

    /// What the app is for, said once, where somebody opening it for the first time will read it.
    private var hero: some View {
        VStack(alignment: .leading, spacing: Spacing.md + 2) {
            Radius.large.shape
                .fill(Palette.accent)
                .frame(width: 52, height: 52)
                .overlay {
                    Text("A")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(SwiftUI.Color.white)
                }
                .shadow(color: Palette.accent.opacity(0.35), radius: 12, y: 6)

            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text("Delegate a task, keep the context")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("Track work on a board, hand any card to Claude Code running on this Mac, and carry what it learned into the next task.")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460, alignment: .leading)
            }

            summary

            Text("Everything stays on this machine. No account, no server.")
                .font(Typography.metadata)
                .foregroundStyle(Palette.textQuaternary)
        }
    }

    @ViewBuilder
    private var summary: some View {
        if model.report == nil {
            Text("Checking…")
                .font(Typography.cardBody)
                .foregroundStyle(Palette.textTertiary)
        } else if model.isReady {
            StatusChip(
                symbol: "checkmark",
                title: "Everything ASD needs is installed and signed in",
                tint: Palette.running,
                size: .medium
            )
        } else {
            let count = model.report?.blocking.count ?? 0
            StatusChip(
                symbol: "exclamationmark",
                title: "\(count) item\(count == 1 ? "" : "s") must be fixed before agents can run",
                tint: Palette.attention,
                size: .medium
            )
        }
    }

    @ViewBuilder
    private var hookStatus: some View {
        switch hooks.status {
        case .running(let endpoint):
            HStack(spacing: Spacing.sm + 2) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.running)
                Text("Session updates are arriving on \(endpoint.absoluteString)")
                    .font(Typography.control)
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(Spacing.md)
            .softCallout(Palette.running)

        case .notInstalled(let reason):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(spacing: Spacing.sm + 2) {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.attention)
                    Text("Session updates are not being received.")
                        .font(Typography.controlEmphasis)
                        .foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 0)
                }
                Text(reason)
                    .font(Typography.metadata)
                    .foregroundStyle(Palette.textTertiary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Spacing.xl)
            }
            .padding(Spacing.md)
            .softCallout(Palette.attention)

        case .stopped:
            EmptyView()
        }
    }
}

private struct CheckRow: View {
    let entry: EnvironmentDoctor.Report.Entry
    let isFixing: Bool
    let failure: String?
    let fix: () -> Void

    @State private var showsDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.md) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(Typography.cardTitle)
                        .foregroundStyle(Palette.textPrimary)
                    Text(entry.result.summary)
                        .font(Typography.numericSmall)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: Spacing.sm)

                if isFixing {
                    ProgressView().controlSize(.small)
                } else if let remedy = entry.result.remedy {
                    Button(remedy.title, action: fix)
                        .buttonStyle(SoftButtonStyle())
                }

                if entry.result.detail != nil || failure != nil {
                    Button {
                        withAnimation(.snappy) { showsDetail.toggle() }
                    } label: {
                        Image(systemName: showsDetail ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                }
            }

            if showsDetail {
                VStack(alignment: .leading, spacing: Spacing.sm - 2) {
                    if let detail = entry.result.detail {
                        Text(detail).foregroundStyle(Palette.textSecondary)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(Palette.failure)
                    }
                    if case .instructions(let text)? = entry.result.remedy?.action {
                        Text(text).foregroundStyle(Palette.textSecondary)
                    }
                }
                .font(Typography.codeSmall)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.md)
                .surface(.sunken, radius: .medium)
                .padding(.leading, Spacing.xxl - 2)
            }
        }
        .padding(Spacing.md + 2)
    }

    private var symbol: String {
        switch entry.result.status {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.circle.fill"
        }
    }

    private var tint: SwiftUI.Color {
        switch entry.result.status {
        case .ok: Palette.running
        case .warning: Palette.attention
        case .failed: Palette.failure
        }
    }
}
