import ASDApp
import ASDCore
import ASDData
import ASDJira
import SwiftUI

/// The five-step wizard from spec §9.
///
/// Every step checks itself as soon as it can, and every failure is shown next to the field that
/// caused it with something to do about it.
struct JiraWizardView: View {
    @State private var wizard: JiraConnectionWizard
    @State private var boardTitle = ""
    /// Where Back goes from the first step. Set by whoever opened this — the new-board wizard
    /// sends it back to its kind step, so choosing "Jira mirror" is not a one-way door.
    let back: (() -> Void)?
    let dismiss: () -> Void
    let onCreated: (Board) -> Void

    init(
        services: AppServices,
        back: (() -> Void)? = nil,
        dismiss: @escaping () -> Void,
        onCreated: @escaping (Board) -> Void
    ) {
        _wizard = State(initialValue: services.makeJiraWizard())
        self.back = back
        self.dismiss = dismiss
        self.onCreated = onCreated
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Form {
                switch wizard.step {
                case .address: addressStep
                case .credentials: credentialsStep
                case .verify, .source: sourceStep
                case .preview: previewStep
                }

                if let error = wizard.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                }
            }
            .formStyle(.grouped)

            footer
        }
        .frame(width: 560, height: 600)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.merge")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Add a Jira board").font(.headline)
                Text(stepDescription).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if wizard.isWorking { ProgressView().controlSize(.small) }
        }
        .padding()
        .background(.bar)
    }

    private var stepDescription: String {
        switch wizard.step {
        case .address: "Where is your Jira?"
        case .credentials: "Sign in"
        case .verify, .source: "What should this board show?"
        case .preview: "Check before creating"
        }
    }

    // MARK: - Steps

    private var addressStep: some View {
        Section {
            TextField("acme.atlassian.net", text: $wizard.address)
                .onSubmit { Task { await wizard.submitAddress() } }
        } footer: {
            Text("Paste the address or any page from your Jira — a board, an issue, anything.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var credentialsStep: some View {
        Group {
            // Spec §9: a second board on a site the user already signed into must offer the
            // existing connection rather than asking for the token again.
            if let existing = wizard.existingConnection {
                Section {
                    LabeledContent("Already signed in as", value: existing.accountDescription)
                    Button("Use this connection") { Task { await wizard.useExistingConnection() } }
                } footer: {
                    Text("The token is already in your Keychain; you do not need it again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                TextField("Email", text: $wizard.email)
                    .onChange(of: wizard.email) { _, _ in
                        Task { await wizard.checkForExistingConnection() }
                    }
                SecureField("API token", text: $wizard.apiToken)
                    .onSubmit { Task { await wizard.verify() } }
                Link("Create an API token", destination: wizard.tokenCreationURL)
            } footer: {
                Text("The token is stored in your Keychain and sent only to your Jira.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var sourceStep: some View {
        if let account = wizard.account {
            Section {
                LabeledContent("Signed in as", value: account.displayName)
            }
        }

        // Spec §9 step 4: boards first, an empty JQL field last. Someone who is on several
        // boards wants exactly what those boards show.
        if !wizard.availableBoards.isEmpty {
            Section("Your Jira boards") {
                ForEach(wizard.availableBoards) { board in
                    Button {
                        Task {
                            await wizard.choose(board: board)
                            boardTitle = board.name
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(board.name)
                                if let project = board.projectKey {
                                    Text(project).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if case .jiraBoard(let id, _) = wizard.sourceForDisplay, id == board.id {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if !wizard.availableFilters.isEmpty {
            Section("Saved filters") {
                ForEach(wizard.availableFilters) { filter in
                    Button {
                        wizard.choose(filter: filter)
                        boardTitle = filter.name
                    } label: {
                        Text(filter.name)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        Section {
            TextEditor(text: jqlBinding)
                .font(.callout.monospaced())
                .frame(minHeight: 60)
        } header: {
            Text("JQL")
        } footer: {
            Text("Always visible and always editable, whichever route you took.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var previewStep: some View {
        Section {
            TextField("Board name", text: $boardTitle)
        }

        Section("Preview") {
            if let count = wizard.previewCount {
                LabeledContent("Matching issues", value: "\(count)")
            }
            // Spec §9: zero is not an error, but an empty board after setup looks like a bug.
            if wizard.previewIsEmpty {
                Label("This query matches nothing right now. The board will be empty.",
                      systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
            ForEach(wizard.previewIssues, id: \.key) { issue in
                HStack(spacing: 8) {
                    Text(issue.key)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text(issue.summary).lineLimit(1)
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if wizard.step != .address {
                Button("Back") { wizard.back() }
            } else if let back {
                Button("Back", action: back)
            }
            Spacer()
            Button("Cancel", role: .cancel, action: dismiss)
            Button(primaryTitle) { Task { await advance() } }
                .disabled(!canAdvance || wizard.isWorking)
                .keyboardShortcut(.defaultAction)
        }
        .padding()
        .background(.bar)
    }

    private var primaryTitle: LocalizedStringKey {
        switch wizard.step {
        case .address: "Continue"
        case .credentials: "Sign In"
        case .verify, .source: "Preview"
        case .preview: "Create Board"
        }
    }

    private var canAdvance: Bool {
        switch wizard.step {
        case .address: !wizard.address.trimmingCharacters(in: .whitespaces).isEmpty
        case .credentials: !wizard.email.isEmpty && !wizard.apiToken.isEmpty
        case .verify, .source: !wizard.jql.trimmingCharacters(in: .whitespaces).isEmpty
        case .preview: !boardTitle.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func advance() async {
        switch wizard.step {
        case .address:
            await wizard.submitAddress()
        case .credentials:
            await wizard.verify()
        case .verify, .source:
            await wizard.loadPreview()
        case .preview:
            if let board = await wizard.createBoard(title: boardTitle) {
                onCreated(board)
                dismiss()
            }
        }
    }

    private var jqlBinding: Binding<String> {
        Binding(
            get: { wizard.jql },
            set: { wizard.useCustomJQL($0) }
        )
    }
}
