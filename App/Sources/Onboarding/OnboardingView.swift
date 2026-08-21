import ASDApp
import ASDCore
import SwiftUI

/// The setup checklist. Spec §10: every row states what it found and offers a way to fix it.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    /// Shown here because the alternative — session states that silently never change — reads
    /// as the app being broken rather than as the hooks not being installed.
    let hooks: HookService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                hookStatus
                VStack(spacing: 0) {
                    ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider().padding(.leading, 44) }
                        CheckRow(
                            entry: entry,
                            isFixing: model.runningRemedyID == entry.id,
                            failure: model.remedyFailures[entry.id],
                            fix: { Task { await model.applyRemedy(for: entry.id) } }
                        )
                    }
                }
                .background(.background.secondary, in: .rect(cornerRadius: 10))
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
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

    @ViewBuilder
    private var hookStatus: some View {
        switch hooks.status {
        case .running(let endpoint):
            Label("Session updates are arriving on \(endpoint.absoluteString)",
                  systemImage: "antenna.radiowaves.left.and.right")
                .font(.callout)
                .foregroundStyle(.green)
        case .notInstalled(let reason):
            VStack(alignment: .leading, spacing: 4) {
                Label("Session updates are not being received.", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        case .stopped:
            EmptyView()
        }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Environment")
                .font(.title2.weight(.semibold))
            if model.report == nil {
                Text("Checking…").foregroundStyle(.secondary)
            } else if model.isReady {
                Label("Everything ASD needs is installed and signed in.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                let count = model.report?.blocking.count ?? 0
                Label(
                    "^[\(count) item](inflect: true) must be fixed before agents can run.",
                    systemImage: "exclamationmark.circle.fill"
                )
                .foregroundStyle(.orange)
            }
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .font(.title3)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.body.weight(.medium))
                    Text(entry.result.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isFixing {
                    ProgressView().controlSize(.small)
                } else if let remedy = entry.result.remedy {
                    Button(remedy.title, action: fix)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                if entry.result.detail != nil || failure != nil {
                    Button {
                        withAnimation(.snappy) { showsDetail.toggle() }
                    } label: {
                        Image(systemName: showsDetail ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }

            if showsDetail {
                VStack(alignment: .leading, spacing: 6) {
                    if let detail = entry.result.detail {
                        Text(detail)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                    }
                    if case .instructions(let text)? = entry.result.remedy?.action {
                        Text(text)
                    }
                }
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
                .padding(.leading, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
    }

    private var symbol: String {
        switch entry.result.status {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.circle.fill"
        }
    }

    private var tint: Color {
        switch entry.result.status {
        case .ok: .green
        case .warning: .orange
        case .failed: .red
        }
    }
}
