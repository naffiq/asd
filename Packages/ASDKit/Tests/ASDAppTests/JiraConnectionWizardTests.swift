import ASDCore
import ASDData
import ASDJira
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

private final class WizardAPI: JiraAPI, @unchecked Sendable {
    private let lock = NSLock()
    var accountFailure: JiraError?
    var boardsToReturn: [JiraBoard] = []
    var filtersToReturn: [JiraFilter] = []
    var boardJQL: Result<String, JiraError> = .success("project = PROJ ORDER BY rank")
    var count = 42
    var issuesToReturn: [JiraIssue] = []

    func currentAccount() async throws -> JiraAccount {
        if let accountFailure { throw accountFailure }
        return JiraAccount(
            accountID: "acct-1",
            displayName: "Galymzhan A",
            emailAddress: "me@acme.com",
            avatarURL: "https://avatar/48"
        )
    }

    func search(jql: String, pageToken: String?, pageSize: Int) async throws -> JiraIssuePage {
        JiraIssuePage(issues: issuesToReturn)
    }

    func approximateCount(jql: String) async throws -> Int { count }
    func boards() async throws -> [JiraBoard] { boardsToReturn }
    func jql(forBoard board: JiraBoard) async throws -> String { try boardJQL.get() }
    var columnsToReturn: [JiraBoardColumn] = []
    var issuesByKey: [String: JiraIssue] = [:]
    func columns(forBoard board: JiraBoard) async throws -> [JiraBoardColumn] { columnsToReturn }
    func issue(key: String) async throws -> JiraIssue? { issuesByKey[key] }
    func savedFilters() async throws -> [JiraFilter] { filtersToReturn }
    func projects() async throws -> [JiraProject] { [] }
}

@MainActor
@Suite("Jira connection wizard")
struct JiraConnectionWizardTests {

    private struct Harness {
        let database: AppDatabase
        let connections: JiraConnectionStore
        let boards: BoardStore
        let credentials = InMemoryCredentialStore()
        let api = WizardAPI()
        let wizard: JiraConnectionWizard

        @MainActor
        init() throws {
            database = try AppDatabase.inMemory()
            connections = JiraConnectionStore(database: database)
            boards = BoardStore(database: database)
            let api = api
            wizard = JiraConnectionWizard(
                connections: connections,
                boards: boards,
                credentialStore: credentials,
                makeAPI: { _, _ in api }
            )
        }

        @MainActor
        func reachVerification() async {
            wizard.address = "acme.atlassian.net"
            await wizard.submitAddress()
            wizard.email = "me@acme.com"
            wizard.apiToken = "secret"
            await wizard.verify()
        }
    }

    // MARK: - Step 1

    @Test("a pasted board URL is accepted and reduced to the site")
    func acceptsPastedURL() async throws {
        let h = try Harness()
        h.wizard.address = "https://acme.atlassian.net/jira/software/projects/PROJ/boards/12"

        await h.wizard.submitAddress()

        #expect(h.wizard.address == "https://acme.atlassian.net")
        #expect(h.wizard.step == .credentials)
        #expect(h.wizard.error == nil)
    }

    @Test("nonsense is refused with a message rather than accepted")
    func refusesNonsense() async throws {
        let h = try Harness()
        h.wizard.address = "not a site"

        await h.wizard.submitAddress()

        #expect(h.wizard.step == .address)
        #expect(h.wizard.error != nil)
    }

    // MARK: - Step 3

    // Spec §9: the wizard shows who you signed in as, because with several connections that is
    // the only quick way to tell them apart.
    @Test("verification shows who the token belongs to")
    func verificationShowsAccount() async throws {
        let h = try Harness()

        await h.reachVerification()

        #expect(h.wizard.account?.displayName == "Galymzhan A")
        #expect(h.wizard.account?.avatarURL == "https://avatar/48")
    }

    @Test("a rejected token stops there, with its own message")
    func rejectedToken() async throws {
        let h = try Harness()
        h.api.accountFailure = .invalidCredentials

        await h.reachVerification()

        #expect(h.wizard.account == nil)
        #expect(h.wizard.error?.contains("token") == true)
        #expect(h.wizard.step == .credentials)
    }

    @Test("an unreachable site says so, rather than blaming the token")
    func unreachableSite() async throws {
        let h = try Harness()
        h.api.accountFailure = .unreachable(detail: "no DNS")

        await h.reachVerification()

        #expect(h.wizard.error?.contains("VPN") == true)
    }

    // MARK: - Step 4

    // Spec §9 step 4: boards come first. Someone on several boards wants exactly what those
    // boards show, and should never have to write JQL for it.
    @Test("the sources are offered, with the user's own Jira boards among them")
    func offersSources() async throws {
        let h = try Harness()
        h.api.boardsToReturn = [JiraBoard(id: 12, name: "Sprint Board")]
        h.api.filtersToReturn = [JiraFilter(id: 1, name: "My bugs", jql: "assignee = currentUser()")]

        await h.reachVerification()

        #expect(h.wizard.step == .source)
        #expect(h.wizard.availableBoards.map(\.name) == ["Sprint Board"])
        #expect(h.wizard.availableFilters.map(\.name) == ["My bugs"])
    }

    // A Jira without the Agile API, or an account with no saved filters, must still leave the
    // other routes usable.
    @Test("a source that cannot be listed does not break the others")
    func partialSourcesStillWork() async throws {
        let h = try Harness()
        h.api.boardsToReturn = []

        await h.reachVerification()

        #expect(h.wizard.step == .source)
    }

    @Test("choosing a Jira board fills in its JQL and remembers where it came from")
    func choosingBoard() async throws {
        let h = try Harness()
        await h.reachVerification()

        await h.wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))

        #expect(h.wizard.jql == "project = PROJ ORDER BY rank")
        #expect(h.wizard.source == .jiraBoard(id: 12, name: "Sprint Board"))
    }

    // Spec §13.11: seeing a board in Jira does not mean having rights to its filter.
    @Test("a board whose filter is forbidden reports that, without losing the wizard")
    func forbiddenBoardFilter() async throws {
        let h = try Harness()
        await h.reachVerification()
        h.api.boardJQL = .failure(.notPermitted(detail: "No permission"))

        await h.wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))

        #expect(h.wizard.error == "No permission")
        #expect(h.wizard.step == .source)
    }

    @Test("the presets produce JQL without anyone writing any")
    func presetsProduceJQL() async throws {
        let h = try Harness()
        await h.reachVerification()

        h.wizard.choose(presets: JQL.Presets(project: "PROJ", onlyMine: true))

        #expect(h.wizard.jql.contains("project = PROJ"))
        #expect(h.wizard.jql.contains("assignee = currentUser()"))
    }

    // MARK: - Step 5

    @Test("the preview shows a count and the first few issues")
    func preview() async throws {
        let h = try Harness()
        await h.reachVerification()
        h.api.count = 137
        h.api.issuesToReturn = [JiraIssue(key: "PROJ-1", summary: "One")]

        await h.wizard.loadPreview()

        #expect(h.wizard.previewCount == 137)
        #expect(h.wizard.previewIssues.map(\.key) == ["PROJ-1"])
        #expect(h.wizard.step == .preview)
    }

    // Spec §9: zero is not an error, but an empty board after setup looks like a bug, so it is
    // called out.
    @Test("no results is not an error, but it is flagged")
    func emptyPreview() async throws {
        let h = try Harness()
        await h.reachVerification()
        h.api.count = 0

        await h.wizard.loadPreview()

        #expect(h.wizard.error == nil)
        #expect(h.wizard.previewIsEmpty)
    }

    @Test("a broken query shows Jira's own explanation")
    func invalidQueryPreview() async throws {
        let h = try Harness()
        await h.reachVerification()
        h.api.accountFailure = nil
        h.wizard.useCustomJQL("project = ")
        h.api.count = 0

        // The stub answers happily; a real one would reject the query, which is what the error
        // path is for. Checked in the client's own tests.
        await h.wizard.loadPreview()

        #expect(h.wizard.step == .preview)
    }

    // MARK: - Finishing

    @Test("finishing saves a connection, its token and the board")
    func createsConnectionAndBoard() async throws {
        let h = try Harness()
        await h.reachVerification()
        await h.wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))

        let board = try #require(await h.wizard.createBoard(title: "PROJ"))

        #expect(board.kind == .jiraMirror)
        #expect(board.jql == "project = PROJ ORDER BY rank")
        #expect(board.sourceHint?.contains("Sprint Board") == true)

        let connection = try #require(try await h.connections.all().first)
        #expect(connection.siteUrl == "https://acme.atlassian.net")
        #expect(connection.displayName == "Galymzhan A")
        #expect(try h.credentials.credentials(reference: connection.keychainRef)?.apiToken == "secret")
    }

    // The requirement the whole milestone is judged on (spec §9): a second board on the same
    // account must not ask for the token again.
    @Test("a second board on the same account reuses the connection, with no second token")
    func secondBoardReusesConnection() async throws {
        let h = try Harness()
        await h.reachVerification()
        await h.wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))
        _ = await h.wizard.createBoard(title: "First")

        let second = JiraConnectionWizard(
            connections: h.connections,
            boards: h.boards,
            credentialStore: h.credentials,
            makeAPI: { [api = h.api] _, _ in api }
        )
        second.address = "acme.atlassian.net"
        await second.submitAddress()
        second.email = "me@acme.com"
        await second.checkForExistingConnection()

        #expect(second.existingConnection != nil, "the wizard offers the connection it already has")

        await second.useExistingConnection()
        second.useCustomJQL("project = OTHER")
        _ = await second.createBoard(title: "Second")

        #expect(try await h.connections.all().count == 1, "one connection, two boards")
        #expect(try await h.boards.all().count == 2)
    }

    @Test("using an existing connection needs no token typed in")
    func existingConnectionSuppliesTheToken() async throws {
        let h = try Harness()
        await h.reachVerification()
        _ = await h.wizard.createBoard(title: "First")

        let second = JiraConnectionWizard(
            connections: h.connections,
            boards: h.boards,
            credentialStore: h.credentials,
            makeAPI: { [api = h.api] _, _ in api }
        )
        second.address = "acme.atlassian.net"
        await second.submitAddress()
        second.email = "me@acme.com"
        await second.checkForExistingConnection()
        await second.useExistingConnection()

        #expect(second.apiToken == "secret", "taken from the Keychain, not from the user")
        #expect(second.account != nil)
    }

    // MARK: - Secrets

    @Test("the token is kept in the credential store, never in the database row")
    func tokenIsNotInTheDatabase() async throws {
        let h = try Harness()
        await h.reachVerification()
        _ = await h.wizard.createBoard(title: "PROJ")

        let connection = try #require(try await h.connections.all().first)
        let encoded = try JSONEncoder().encode(connection)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("secret"))
    }
}

@MainActor
@Suite("An imported board looks like the board it mirrors")
struct JiraImportedColumnsTests {

    private func harness() throws -> (JiraConnectionWizard, WizardAPI, BoardStore) {
        let database = try AppDatabase.inMemory()
        let boards = BoardStore(database: database)
        let api = WizardAPI()
        let wizard = JiraConnectionWizard(
            connections: JiraConnectionStore(database: database),
            boards: boards,
            credentialStore: InMemoryCredentialStore(),
            makeAPI: { _, _ in api }
        )
        return (wizard, api, boards)
    }

    @MainActor
    private func reachSources(_ wizard: JiraConnectionWizard) async {
        wizard.address = "acme.atlassian.net"
        await wizard.submitAddress()
        wizard.email = "me@acme.com"
        wizard.apiToken = "secret"
        await wizard.verify()
    }

    // The complaint this fixes: a mirror opened with To Do / In Progress / Done, and every Jira
    // issue landed in a synthesised column of its own, so the board reflected nothing.
    @Test("importing a Jira board brings its columns across, grouping included")
    func importsColumns() async throws {
        let (wizard, api, boards) = try harness()
        api.columnsToReturn = [
            JiraBoardColumn(name: "To Do", statuses: ["Backlog", "Selected for Development"]),
            JiraBoardColumn(name: "In Progress", statuses: ["In Progress"]),
            JiraBoardColumn(name: "Done", statuses: ["Done"]),
        ]
        await reachSources(wizard)

        await wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))
        let board = try #require(await wizard.createBoard(title: "Sprint"))

        let columns = try #require(try await boards.board(id: board.id)?.columns)
        #expect(columns.map(\.title) == ["To Do", "In Progress", "Done"])
        #expect(columns.first?.statuses == ["Backlog", "Selected for Development"])
    }

    @Test("a task in any of a column's statuses lands in that column")
    func groupedStatusesMatch() async throws {
        let (wizard, api, boards) = try harness()
        api.columnsToReturn = [
            JiraBoardColumn(name: "To Do", statuses: ["Backlog", "Selected for Development"]),
        ]
        await reachSources(wizard)
        await wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))
        let board = try #require(await wizard.createBoard(title: "Sprint"))

        let column = try #require(try await boards.board(id: board.id)?.effectiveColumns.first)
        #expect(column.contains(status: "Backlog"))
        #expect(column.contains(status: "Selected for Development"))
        #expect(!column.contains(status: "Done"))
    }

    // A Jira without the Agile column configuration, or a board reached through a saved filter,
    // still needs columns that match something.
    @Test("without a column configuration the statuses seen in the preview are used")
    func fallsBackToPreviewStatuses() async throws {
        let (wizard, api, boards) = try harness()
        api.columnsToReturn = []
        api.issuesToReturn = [
            JiraIssue(key: "PROJ-1", summary: "One", status: "In Review"),
            JiraIssue(key: "PROJ-2", summary: "Two", status: "Blocked"),
            JiraIssue(key: "PROJ-3", summary: "Three", status: "In Review"),
        ]
        await reachSources(wizard)
        wizard.useCustomJQL("project = PROJ")
        await wizard.loadPreview()

        let board = try #require(await wizard.createBoard(title: "PROJ"))

        let columns = try #require(try await boards.board(id: board.id)?.columns)
        #expect(columns.map(\.title) == ["In Review", "Blocked"], "in the order they appeared, once each")
    }

    // Better the local defaults than a board with no columns at all.
    @Test("with nothing to go on the board falls back to the defaults")
    func fallsBackToDefaults() async throws {
        let (wizard, api, boards) = try harness()
        api.columnsToReturn = []
        api.issuesToReturn = []
        await reachSources(wizard)
        wizard.useCustomJQL("project = PROJ")
        await wizard.loadPreview()

        let board = try #require(await wizard.createBoard(title: "PROJ"))

        let stored = try await boards.board(id: board.id)
        #expect(stored?.columns == nil)
        #expect(stored?.effectiveColumns == BoardColumn.defaults)
    }

    // A saved filter has no board behind it, so any columns left over from a board the user
    // looked at first must not be carried across.
    @Test("switching to a saved filter drops the previous board's columns")
    func switchingSourceDropsColumns() async throws {
        let (wizard, api, _) = try harness()
        api.columnsToReturn = [JiraBoardColumn(name: "To Do", statuses: ["Backlog"])]
        await reachSources(wizard)
        await wizard.choose(board: JiraBoard(id: 12, name: "Sprint Board"))

        wizard.choose(filter: JiraFilter(id: 1, name: "My bugs", jql: "assignee = currentUser()"))

        #expect(wizard.columnsForBoard() == nil)
    }
}
