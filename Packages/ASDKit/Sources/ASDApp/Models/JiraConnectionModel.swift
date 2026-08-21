import ASDCore
import ASDData
import ASDJira
import Foundation
import Observation

/// The five-step wizard from spec §9.
///
/// Its quality decides whether the integration gets used at all, so each step verifies itself
/// immediately and every failure carries an action rather than a message.
@Observable
@MainActor
public final class JiraConnectionWizard {
    public enum Step: Int, Sendable, CaseIterable {
        case address
        case credentials
        case verify
        case source
        case preview
    }

    /// How the board's JQL was arrived at, kept in `board.source_hint` so the board can later
    /// say "imported from the Jira board Sprint Board" and offer to refresh it.
    public enum Source: Sendable, Equatable {
        case jiraBoard(id: Int, name: String)
        case savedFilter(id: Int, name: String)
        case presets(JQL.Presets)
        case custom

        var hint: String {
            switch self {
            case .jiraBoard(let id, let name): #"{"kind":"board","id":\#(id),"name":"\#(name)"}"#
            case .savedFilter(let id, let name): #"{"kind":"filter","id":\#(id),"name":"\#(name)"}"#
            case .presets: #"{"kind":"presets"}"#
            case .custom: #"{"kind":"custom"}"#
            }
        }
    }

    public private(set) var step: Step = .address
    public private(set) var isWorking = false
    public private(set) var error: String?

    // Step 1
    public var address = ""
    public private(set) var site: JiraSite?
    /// An existing connection for this site and email. Spec §9: offer it rather than making the
    /// user type the token again.
    public private(set) var existingConnection: JiraConnection?

    // Step 2
    public var email = ""
    public var apiToken = ""

    // Step 3
    public private(set) var account: JiraAccount?

    // Step 4
    public private(set) var availableBoards: [JiraBoard] = []
    public private(set) var availableFilters: [JiraFilter] = []
    public private(set) var availableProjects: [JiraProject] = []
    public var jql = ""
    public private(set) var source: Source = .custom
    /// The Jira board's own columns, when one was imported. Without them a mirror would open
    /// with To Do / In Progress / Done and every issue would land in a column of its own.
    public private(set) var importedColumns: [BoardColumn] = []

    // Step 5
    public private(set) var previewCount: Int?
    public private(set) var previewIssues: [JiraIssue] = []

    private let connections: JiraConnectionStore
    private let boards: BoardStore
    private let credentialStore: any JiraCredentialStoring
    private let makeAPI: @MainActor (JiraSite, JiraCredentials) -> any JiraAPI

    public init(
        connections: JiraConnectionStore,
        boards: BoardStore,
        credentialStore: any JiraCredentialStoring,
        makeAPI: @escaping @MainActor (JiraSite, JiraCredentials) -> any JiraAPI
    ) {
        self.connections = connections
        self.boards = boards
        self.credentialStore = credentialStore
        self.makeAPI = makeAPI
    }

    // MARK: - Step 1: address

    public func submitAddress() async {
        error = nil
        do {
            let site = try JiraSiteNormalizer.normalize(address)
            self.site = site
            address = site.baseURL.absoluteString
            // Filled in once the email is known; checked again there.
            existingConnection = nil
            step = .credentials
        } catch {
            self.error = "That does not look like a Jira address."
        }
    }

    // MARK: - Step 2: credentials

    /// Where the user goes to create a token. Cloud and Server keep them in different places.
    public var tokenCreationURL: URL {
        site?.deployment == .server
            ? (site?.baseURL.appendingPathComponent("secure/ViewProfile.jspa")
                ?? URL(string: "https://id.atlassian.com")!)
            : URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")!
    }

    /// Looks for a connection the user already has for this site and email.
    public func checkForExistingConnection() async {
        guard let site else { return }
        existingConnection = try? await connections.connection(
            siteURL: site.baseURL.absoluteString,
            email: email.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Continues with a connection that already exists, skipping the token entirely.
    public func useExistingConnection() async {
        guard let existing = existingConnection,
              let credentials = try? credentialStore.credentials(reference: existing.keychainRef)
        else {
            error = "That connection's token could not be read. Enter it again."
            return
        }
        email = credentials.email
        apiToken = credentials.apiToken
        await verify()
    }

    // MARK: - Step 3: verification

    /// Spec §9 step 3: checked immediately, not behind a Next button, and each failure gets its
    /// own message because each has a different fix.
    public func verify() async {
        guard let site else { return }
        isWorking = true
        error = nil
        defer { isWorking = false }

        let api = makeAPI(site, JiraCredentials(email: email, apiToken: apiToken))
        do {
            account = try await api.currentAccount()
            step = .verify
            await loadSources()
        } catch let error as JiraError {
            self.error = error.errorDescription
            account = nil
        } catch {
            self.error = String(describing: error)
            account = nil
        }
    }

    // MARK: - Step 4: what to sync

    /// Spec §9 step 4: an empty JQL field is never the first thing offered. Boards come first,
    /// because someone who is on several boards wants exactly what those boards show.
    private func loadSources() async {
        guard let site else { return }
        let api = makeAPI(site, JiraCredentials(email: email, apiToken: apiToken))

        // Each is optional: a Jira without the Agile API, or an account with no saved filters,
        // still leaves the other routes usable.
        availableBoards = (try? await api.boards()) ?? []
        availableFilters = (try? await api.savedFilters()) ?? []
        availableProjects = (try? await api.projects()) ?? []
        step = .source
    }

    /// The chosen source, for ticking the selected row.
    public var sourceForDisplay: Source { source }

    public func choose(board: JiraBoard) async {
        guard let site else { return }
        isWorking = true
        defer { isWorking = false }

        let api = makeAPI(site, JiraCredentials(email: email, apiToken: apiToken))
        do {
            jql = try await api.jql(forBoard: board)
            source = .jiraBoard(id: board.id, name: board.name)
            // Best effort: a Jira without the Agile column configuration still imports, it just
            // falls back to columns derived from the statuses that actually turn up.
            importedColumns = ((try? await api.columns(forBoard: board)) ?? []).map { column in
                BoardColumn(
                    id: BoardColumn.makeID(from: column.name),
                    title: column.name,
                    statuses: column.statuses
                )
            }
            error = nil
        } catch let error as JiraError {
            // Spec §13.11: seeing a board does not mean having rights to its filter.
            self.error = error.errorDescription
        } catch {
            self.error = String(describing: error)
        }
    }

    public func choose(filter: JiraFilter) {
        jql = filter.jql
        source = .savedFilter(id: filter.id, name: filter.name)
        importedColumns = []
    }

    public func choose(presets: JQL.Presets) {
        jql = JQL.build(from: presets)
        source = .presets(presets)
    }

    public func useCustomJQL(_ value: String) {
        jql = value
        source = .custom
    }

    // MARK: - Step 5: preview

    /// Spec §9 step 5: the count and the first ten, before the board exists. Zero results is not
    /// an error, but it is called out — an empty board after setup looks like a bug.
    public func loadPreview() async {
        guard let site else { return }
        isWorking = true
        error = nil
        defer { isWorking = false }

        let api = makeAPI(site, JiraCredentials(email: email, apiToken: apiToken))
        do {
            async let count = api.approximateCount(jql: jql)
            async let page = api.search(jql: jql, pageToken: nil, pageSize: 10)
            previewCount = try await count
            previewIssues = try await page.issues
            step = .preview
        } catch let error as JiraError {
            self.error = error.errorDescription
            previewCount = nil
            previewIssues = []
        } catch {
            self.error = String(describing: error)
        }
    }

    public var previewIsEmpty: Bool { previewCount == 0 }

    // MARK: - Finishing

    /// Saves the connection and the board.
    @discardableResult
    public func createBoard(title: String) async -> Board? {
        guard let site, let account else { return nil }
        isWorking = true
        defer { isWorking = false }

        do {
            let connection = try await connection(for: site, account: account)
            var board = try await boards.create(title: title, kind: .jiraMirror)
            board.connectionId = connection.id
            board.jql = jql
            board.sourceHint = source.hint
            board.columns = columnsForBoard()
            try await boards.update(board)
            return board
        } catch {
            self.error = String(describing: error)
            return nil
        }
    }

    /// The mirror's columns: the Jira board's own when one was imported, otherwise derived from
    /// the statuses the preview actually returned. Either beats the local defaults, which match
    /// nothing a Jira issue ever carries.
    func columnsForBoard() -> [BoardColumn]? {
        if !importedColumns.isEmpty { return importedColumns }

        var seen = Set<String>()
        let fromPreview = previewIssues
            .compactMap(\.status)
            .filter { seen.insert($0).inserted }
            .map { BoardColumn(id: $0, title: $0) }
        return fromPreview.isEmpty ? nil : fromPreview
    }

    /// Reuses the connection when one already exists for this site and email; the token is
    /// asked for once per connection, never once per board (spec §9).
    private func connection(for site: JiraSite, account: JiraAccount) async throws -> JiraConnection {
        let credentials = JiraCredentials(email: email, apiToken: apiToken)
        let siteURL = site.baseURL.absoluteString

        if var existing = try await connections.connection(
            siteURL: siteURL, email: credentials.email
        ) {
            try credentialStore.save(credentials, reference: existing.keychainRef)
            existing.status = .ok
            existing.displayName = account.displayName
            existing.avatarUrl = account.avatarURL
            existing.accountId = account.accountID
            try await connections.update(existing)
            return existing
        }

        let connection = JiraConnection(
            label: site.host,
            siteUrl: siteURL,
            deployment: site.deployment.rawValue,
            accountEmail: credentials.email,
            accountId: account.accountID,
            displayName: account.displayName,
            avatarUrl: account.avatarURL,
            status: .ok,
            lastCheckedAt: .storableNow
        )
        // Saved before the row, so a connection can never exist without its token.
        try credentialStore.save(credentials, reference: connection.keychainRef)
        return try await connections.create(connection)
    }

    public func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
        error = nil
    }
}
