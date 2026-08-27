import ASDAgent
import ASDCore
import ASDData
import ASDHost
import ASDJira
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
    public let jiraConnections: JiraConnectionStore
    public let jiraCredentials: any JiraCredentialStoring
    public let repositoryProbe: RepositoryProbe
    public let sessionHost: any SessionHost
    public let agentAdapter: any AgentAdapter
    public let worktrees: WorktreeManager

    public init(
        database: AppDatabase,
        databaseURL: URL,
        locator: ExecutableLocator = ExecutableLocator(),
        processRunner: any ProcessRunning = SystemProcessRunner(),
        http: any HTTPClienting = URLSessionHTTPClient(),
        jiraCredentials: any JiraCredentialStoring = KeychainCredentialStore()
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
        self.jiraConnections = JiraConnectionStore(database: database)
        self.jiraCredentials = jiraCredentials
        self.repositoryProbe = RepositoryProbe(locator: locator, runner: processRunner)
        self.sessionHost = TmuxSessionHost(locator: locator, runner: processRunner)
        self.agentAdapter = ClaudeCodeAdapter(locator: locator, runner: processRunner)
        self.worktrees = WorktreeManager(locator: locator, runner: processRunner)
        self.http = http
    }

    public let http: any HTTPClienting

    // MARK: - Jira

    /// One limiter registry for the app: the budget is per connection and shared by every board
    /// on it (spec §9), which only holds if there is a single registry.
    public let jiraLimiters = JiraLimiterRegistry()

    public func makeJiraAPI(for connection: JiraConnection) throws -> any JiraAPI {
        guard let url = URL(string: connection.siteUrl) else {
            throw JiraError.malformedResponse(detail: "the connection has no usable address")
        }
        guard let credentials = try jiraCredentials.credentials(reference: connection.keychainRef)
        else {
            throw JiraError.invalidCredentials
        }
        return JiraRESTClient(
            site: JiraSite(
                baseURL: url,
                deployment: JiraDeployment(rawValue: connection.deployment) ?? .cloud
            ),
            credentials: credentials,
            http: http
        )
    }

    public func makeJiraSyncEngine() -> JiraSyncEngine {
        JiraSyncEngine(
            boards: boards,
            tasks: tasks,
            connections: jiraConnections,
            limiters: jiraLimiters,
            makeAPI: { [self] connection in try makeJiraAPI(for: connection) }
        )
    }

    public func makeJiraWizard() -> JiraConnectionWizard {
        JiraConnectionWizard(
            connections: jiraConnections,
            boards: boards,
            credentialStore: jiraCredentials,
            makeAPI: { [http] site, credentials in
                JiraRESTClient(site: site, credentials: credentials, http: http)
            }
        )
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

    public func makeNewBoardModel() -> NewBoardModel {
        NewBoardModel(boards: boards, workspaces: workspaces, settings: settings)
    }

    public func makeProjectScopeModel() -> ProjectScopeModel {
        ProjectScopeModel(store: projects, settings: settings)
    }

    public func makeProjectModel(for project: Project) -> ProjectModel {
        ProjectModel(
            project: project,
            projects: projects,
            notes: notes,
            boards: boards,
            sessions: sessions
        )
    }

    /// ⌘K. Scoped to a project only for its notes — tasks, boards and sessions are reachable
    /// from anywhere, because "where was that card" is exactly the question that arises when you
    /// are in the wrong project.
    public func makeCommandPaletteModel(projectID: String?) -> CommandPaletteModel {
        CommandPaletteModel(
            boards: boards,
            tasks: tasks,
            notes: notes,
            sessions: sessions,
            projectID: projectID
        )
    }

    public func makeBoardModel(for board: Board) -> BoardModel {
        BoardModel(
            board: board,
            tasks: tasks,
            boards: boards,
            workspaces: workspaces,
            sessions: sessions
        )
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
            launcher: makeSessionLauncher(),
            terminator: terminator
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

    /// Hooks are how session state stops being a guess (invariant §2.2).
    public private(set) lazy var hooks = HookService(sessions: sessions)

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
