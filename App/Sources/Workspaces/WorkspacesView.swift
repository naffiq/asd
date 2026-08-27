import ASDApp
import ASDCore
import ASDData
import SwiftUI

/// Workspaces: the repositories and folders agents can be opened in.
struct WorkspacesView: View {
    @State private var model: WorkspaceListModel
    @State private var workspaceToRemove: Workspace?

    init(services: AppServices) {
        _model = State(initialValue: services.makeWorkspaceListModel())
    }

    var body: some View {
        Group {
            if model.workspaces.isEmpty && model.hasLoaded {
                ContentUnavailableView {
                    Label("No workspaces", systemImage: "folder.badge.gearshape")
                } description: {
                    Text("Add a repository or folder so agents have somewhere to work.")
                } actions: {
                    Button("Add Folder…", action: chooseFolder)
                }
            } else {
                List {
                    ForEach(model.workspaces) { workspace in
                        WorkspaceRow(
                            workspace: workspace,
                            isDefault: model.defaultWorkspaceID == workspace.id,
                            makeDefault: { await model.setDefault(workspace.id) },
                            delete: { workspaceToRemove = workspace }
                        )
                    }
                }
            }
        }
        .navigationTitle("Workspaces")
        .toolbar {
            Button(action: chooseFolder) {
                Label("Add Folder", systemImage: "plus")
            }
        }
        .task { model.start() }
        // Removing a workspace used to happen the instant the menu item was clicked. Nothing
        // that discards a setting should be one accidental click away.
        .confirmationDialog(
            "Remove the workspace “\(workspaceToRemove?.name ?? "")”?",
            isPresented: removalBinding,
            titleVisibility: .visible,
            presenting: workspaceToRemove
        ) { workspace in
            Button("Remove", role: .destructive) {
                Task { await model.delete(workspace) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { workspace in
            // Nothing on disk is touched, and no task or board is deleted — they just fall
            // through to the next rung of the working-directory chain.
            Text("The folder at \(workspace.repoPath) is left alone. Boards and tasks pointing at this workspace keep existing and will ask where to open instead.")
        }
        .sheet(isPresented: pendingBinding) {
            if let info = model.pendingFolder {
                AddWorkspaceSheet(
                    info: info,
                    cancel: { model.cancelPendingFolder() },
                    confirm: { name, useRoot, useWorktree, setup in
                        await model.confirmPendingFolder(
                            name: name,
                            useRepositoryRoot: useRoot,
                            useWorktree: useWorktree,
                            setupCommand: setup
                        )
                    }
                )
            }
        }
    }

    private var removalBinding: Binding<Bool> {
        Binding(
            get: { workspaceToRemove != nil },
            set: { if !$0 { workspaceToRemove = nil } }
        )
    }

    private var pendingBinding: Binding<Bool> {
        Binding(
            get: { model.pendingFolder != nil },
            set: { if !$0 { model.cancelPendingFolder() } }
        )
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Inspect Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.inspect(folder: url.path) }
    }
}

private struct WorkspaceRow: View {
    let workspace: Workspace
    let isDefault: Bool
    let makeDefault: () async -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: workspace.isGit ? "arrow.triangle.branch" : "folder")
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(workspace.name)
                        .font(Typography.cardTitle)
                        .foregroundStyle(Palette.textPrimary)
                    if isDefault {
                        Text("Default")
                            .font(Typography.numericSmall)
                            .padding(.horizontal, Spacing.sm - 2)
                            .padding(.vertical, 1)
                            .background(Palette.statusFill(Palette.accent), in: .capsule)
                    }
                }
                Text(workspace.repoPath)
                    .font(Typography.codeSmall)
                    .foregroundStyle(Palette.textTertiary)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Menu {
                if !isDefault {
                    Button("Make Default") { Task { await makeDefault() } }
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: workspace.repoPath)
                }
                Divider()
                Button("Remove…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, Spacing.xs)
    }

    private var summary: String {
        guard workspace.isGit else { return "Plain folder — agents work in place" }
        let mode = workspace.useWorktree ? "worktree per task" : "works in place"
        return "\(workspace.defaultBranch) · \(mode)"
    }
}

/// Confirms what the probe found before anything is saved: spec §5 wants the path visible and
/// editable, never a surprise.
private struct AddWorkspaceSheet: View {
    let info: RepositoryInfo
    let cancel: () -> Void
    let confirm: (String, Bool, Bool, String?) async -> Workspace?

    @State private var name: String
    @State private var useRepositoryRoot = true
    @State private var useWorktree = true
    @State private var setupCommand = ""

    init(
        info: RepositoryInfo,
        cancel: @escaping () -> Void,
        confirm: @escaping (String, Bool, Bool, String?) async -> Workspace?
    ) {
        self.info = info
        self.cancel = cancel
        self.confirm = confirm
        _name = State(initialValue: info.suggestedName)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                LabeledContent("Path") {
                    Text(effectivePath)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
                if info.isSubdirectoryOfRepository {
                    Toggle("Use the repository root instead of the folder I picked",
                           isOn: $useRepositoryRoot)
                }
            }

            Section {
                if info.isGitRepository {
                    LabeledContent("Default branch", value: info.defaultBranch ?? "main")
                    if info.isDetachedHead {
                        Label("HEAD is detached right now — that is fine, it does not affect this.",
                              systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Create a git worktree per task", isOn: $useWorktree)
                    TextField("Setup command (optional)", text: $setupCommand)
                        .help("Run once after a worktree is created, e.g. npm install")
                } else {
                    // Spec §5: a plain folder is a legitimate workspace, not an error.
                    Label("Not a git repository. Agents will work directly in this folder, with no branch and no worktree.",
                          systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(info.isGitRepository ? "Repository" : "Folder")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                Button("Add Workspace") {
                    Task {
                        _ = await confirm(
                            name,
                            useRepositoryRoot,
                            useWorktree,
                            setupCommand.isEmpty ? nil : setupCommand
                        )
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
            .surface(.chrome)
        }
    }

    private var effectivePath: String {
        useRepositoryRoot ? (info.repositoryRoot ?? info.path) : info.path
    }
}
