import ASDAgent
import ASDCore
import ASDData
import ASDHost
import Foundation

/// Everything the app needs, built once at launch.
///
/// Pure wiring: no behaviour lives here, so the SwiftUI layer can stay free of construction logic
/// and every piece below stays independently testable.
@MainActor
public final class AppServices {
    public let database: AppDatabase
    public let databaseURL: URL
    public let locator: ExecutableLocator
    public let processRunner: any ProcessRunning
    public let doctor: EnvironmentDoctor

    public let boards: BoardStore
    public let projects: ProjectStore
    public let notes: NoteStore
    public let tasks: TaskStore
    public let workspaces: WorkspaceStore
    public let settings: AppSettingsStore
    public let sessions: SessionStore
    public let repositoryProbe: RepositoryProbe
    public let sessionHost: any SessionHost
    public let agentAdapter: any AgentAdapter
    public let worktrees: WorktreeManager

    public init(
        database: AppDatabase,
        databaseURL: URL,
        locator: ExecutableLocator = ExecutableLocator(),
        processRunner: any ProcessRunning = SystemProcessRunner()
    ) {
        self.database = database
        self.databaseURL = databaseURL
        self.locator = locator
        self.processRunner = processRunner
        self.doctor = EnvironmentDoctor(
            checks: StandardChecks.all(locator: locator, runner: processRunner)
        )
        self.boards = BoardStore(database: database)
        self.projects = ProjectStore(database: database)
        self.notes = NoteStore(database: database)
        self.tasks = TaskStore(database: database)
        self.workspaces = WorkspaceStore(database: database)
        self.settings = AppSettingsStore(database: database)
        self.sessions = SessionStore(database: database)
        self.repositoryProbe = RepositoryProbe(locator: locator, runner: processRunner)
        self.sessionHost = TmuxSessionHost(locator: locator, runner: processRunner)
        self.agentAdapter = ClaudeCodeAdapter(locator: locator, runner: processRunner)
        self.worktrees = WorktreeManager(locator: locator, runner: processRunner)
    }

    public static func live() throws -> AppServices {
        let url = try AppDatabase.defaultURL()
        return AppServices(database: try AppDatabase.open(at: url), databaseURL: url)
    }

    // MARK: - Model factories

    public func makeOnboardingModel(openURL: @escaping @MainActor (URL) -> Void) -> OnboardingModel {
        OnboardingModel(doctor: doctor, openURL: openURL)
    }

    public func makeBoardListModel() -> BoardListModel {
        BoardListModel(store: boards)
    }

    public func makeProjectScopeModel() -> ProjectScopeModel {
        ProjectScopeModel(store: projects, settings: settings)
    }

    public func makeProjectModel(for project: Project) -> ProjectModel {
        ProjectModel(project: project, projects: projects, notes: notes, boards: boards)
    }

    public func makeBoardModel(for board: Board) -> BoardModel {
        BoardModel(board: board, tasks: tasks, boards: boards, workspaces: workspaces)
    }

    public func makeWorkspaceListModel() -> WorkspaceListModel {
        WorkspaceListModel(store: workspaces, settings: settings, probe: repositoryProbe)
    }

    public func makeTaskDetailModel(for task: TaskItem) -> TaskDetailModel {
        TaskDetailModel(
            task: task,
            tasks: tasks,
            boards: boards,
            workspaces: workspaces,
            settings: settings,
            sessions: sessions,
            launcher: makeSessionLauncher()
        )
    }

    public func makeSessionLauncher() -> SessionLauncher {
        SessionLauncher(
            sessions: sessions,
            boards: boards,
            tasks: tasks,
            workspaces: workspaces,
            settings: settings,
            host: sessionHost,
            adapter: agentAdapter,
            worktrees: worktrees
        )
    }

    public func makeTerminalTabsModel() -> TerminalTabsModel {
        TerminalTabsModel(sessions: sessions, settings: settings, terminator: terminator)
    }

    public private(set) lazy var terminator = SessionTerminator(
        sessions: sessions,
        host: sessionHost
    )

    /// One reconciler for the whole app: several would race each other writing the same states.
    public private(set) lazy var reconciler: SessionReconciler = {
        let terminator = terminator
        return SessionReconciler(
            sessions: sessions,
            host: sessionHost,
            stopIdleSession: { session in await terminator.stop(session) }
        )
    }()

    public func makeAllSessionsModel() -> AllSessionsModel {
        AllSessionsModel(
            sessions: sessions,
            tasks: tasks,
            terminator: terminator,
            launcher: makeSessionLauncher()
        )
    }
}
