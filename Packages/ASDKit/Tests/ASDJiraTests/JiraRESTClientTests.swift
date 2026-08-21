import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDJira

@Suite("JiraRESTClient")
struct JiraRESTClientTests {

    private func client(
        deployment: JiraDeployment = .cloud,
        _ configure: (FakeHTTPClient) -> Void = { _ in }
    ) -> (JiraRESTClient, FakeHTTPClient) {
        let http = FakeHTTPClient()
        configure(http)
        let client = JiraRESTClient(
            site: JiraSite(
                baseURL: URL(string: "https://acme.atlassian.net")!,
                deployment: deployment
            ),
            credentials: JiraCredentials(email: "me@acme.com", apiToken: "secret-token"),
            http: http
        )
        return (client, http)
    }

    // MARK: - Authentication

    @Test("every request carries basic auth built from the email and token")
    func sendsBasicAuth() async throws {
        let (client, http) = self.client { $0.stub(path: "/myself", json: #"{"displayName":"Me"}"#) }

        _ = try await client.currentAccount()

        let header = try #require(http.requests.first?.headers["Authorization"])
        #expect(header.hasPrefix("Basic "))
        let decoded = String(
            decoding: Data(base64Encoded: String(header.dropFirst("Basic ".count)))!,
            as: UTF8.self
        )
        #expect(decoded == "me@acme.com:secret-token")
    }

    // Spec §9: the wizard shows who you signed in as, because with several connections it is the
    // only quick way to tell them apart.
    @Test("the account check reads the name and avatar")
    func readsAccount() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/myself", json: """
                {
                  "accountId": "5b10a2844c",
                  "displayName": "Galymzhan A",
                  "emailAddress": "me@acme.com",
                  "avatarUrls": {"48x48": "https://avatar.example/48"}
                }
                """)
        }

        let account = try await client.currentAccount()

        #expect(account.accountID == "5b10a2844c")
        #expect(account.displayName == "Galymzhan A")
        #expect(account.avatarURL == "https://avatar.example/48")
    }

    @Test("a wrong token is reported as such, not as a generic failure")
    func unauthorizedAccount() async {
        let (client, _) = self.client { $0.stub(path: "/myself", status: 401) }

        await #expect(throws: JiraError.invalidCredentials) {
            try await client.currentAccount()
        }
    }

    @Test("an address that is not a Jira says so")
    func notJira() async {
        let (client, _) = self.client { $0.stub(path: "/myself", status: 404, json: "<html>") }

        await #expect(throws: JiraError.notJira) {
            try await client.currentAccount()
        }
    }

    @Test("an unreachable site is not confused with a rejected token")
    func unreachable() async {
        let (client, _) = self.client { $0.stub(path: "/myself", failure: .cannotReachHost("no DNS")) }

        await #expect(throws: JiraError.unreachable(detail: "no DNS")) {
            try await client.currentAccount()
        }
    }

    // MARK: - Cloud search

    // `/rest/api/3/search` returns 410 on Cloud now; `fields` is mandatory on its replacement.
    @Test("Cloud searches the current endpoint, with an explicit field list")
    func cloudSearchEndpoint() async throws {
        let (client, http) = self.client {
            $0.stub(path: "/search/jql", json: #"{"issues":[]}"#)
        }

        _ = try await client.search(jql: "project = PROJ", pageToken: nil, pageSize: 50)

        let request = try #require(http.requests.first)
        #expect(request.url.path == "/rest/api/3/search/jql")
        #expect(request.method == .post)
        let body = try JSONSerialization.jsonObject(with: request.body!) as! [String: Any]
        #expect(body["jql"] as? String == "project = PROJ")
        #expect(body["fields"] as? [String] == JiraFields.wanted)
    }

    @Test("a Cloud page carries its cursor, and the last one does not")
    func cloudPagination() async throws {
        let (client, http) = self.client {
            $0.stub(path: "/search/jql", json: """
                {"issues":[{"key":"PROJ-1","fields":{"summary":"One"}}],"nextPageToken":"abc"}
                """)
        }

        let page = try await client.search(jql: "project = PROJ", pageToken: nil, pageSize: 50)

        #expect(page.issues.map(\.key) == ["PROJ-1"])
        #expect(page.nextPageToken == "abc")
        #expect(!page.isLastPage)

        http.stub(path: "/search/jql", json: #"{"issues":[{"key":"PROJ-2","fields":{}}]}"#)
        let last = try await client.search(jql: "project = PROJ", pageToken: "abc", pageSize: 50)

        #expect(last.isLastPage)
        let body = try JSONSerialization.jsonObject(with: http.requests.last!.body!) as! [String: Any]
        #expect(body["nextPageToken"] as? String == "abc")
    }

    // The new endpoint dropped `total`, so the preview's count is a separate call.
    @Test("the count comes from the approximate-count endpoint on Cloud")
    func cloudApproximateCount() async throws {
        let (client, http) = self.client {
            $0.stub(path: "/search/approximate-count", json: #"{"count":137}"#)
        }

        #expect(try await client.approximateCount(jql: "project = PROJ") == 137)
        #expect(http.requests.first?.url.path == "/rest/api/3/search/approximate-count")
    }

    // MARK: - Server search

    @Test("Server uses the classic endpoint and offset pagination")
    func serverSearchEndpoint() async throws {
        let (client, http) = self.client(deployment: .server) {
            $0.stub(path: "/search", json: #"{"issues":[],"total":0,"startAt":0}"#)
        }

        _ = try await client.search(jql: "project = PROJ", pageToken: nil, pageSize: 50)

        let request = try #require(http.requests.first)
        #expect(request.url.path == "/rest/api/2/search")
        let body = try JSONSerialization.jsonObject(with: request.body!) as! [String: Any]
        #expect(body["startAt"] as? Int == 0)
    }

    @Test("Server pages until the total is consumed")
    func serverPagination() async throws {
        let (client, _) = self.client(deployment: .server) {
            $0.stub(path: "/search", json: """
                {"issues":[{"key":"PROJ-1","fields":{}},{"key":"PROJ-2","fields":{}}],"total":5}
                """)
        }

        let page = try await client.search(jql: "project = PROJ", pageToken: nil, pageSize: 2)

        #expect(page.nextPageToken == "2", "the offset for the next page")
    }

    @Test("Server stops when the last page has been read")
    func serverLastPage() async throws {
        let (client, _) = self.client(deployment: .server) {
            $0.stub(path: "/search", json: #"{"issues":[{"key":"PROJ-5","fields":{}}],"total":5}"#)
        }

        let page = try await client.search(jql: "project = PROJ", pageToken: "4", pageSize: 2)

        #expect(page.isLastPage)
    }

    // An empty page with a non-zero total would otherwise loop forever.
    @Test("an empty page ends the paging even when the total says otherwise")
    func serverEmptyPageStops() async throws {
        let (client, _) = self.client(deployment: .server) {
            $0.stub(path: "/search", json: #"{"issues":[],"total":100}"#)
        }

        let page = try await client.search(jql: "project = PROJ", pageToken: "0", pageSize: 50)

        #expect(page.isLastPage)
    }

    // MARK: - Issue parsing

    @Test("an issue is reduced to what the tracker stores")
    func parsesIssue() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/search/jql", json: """
                {"issues":[{
                  "key": "PROJ-1",
                  "fields": {
                    "summary": "Fix the parser",
                    "description": "It drops the last line.",
                    "status": {"name": "In Progress"},
                    "assignee": {"displayName": "Galymzhan A"},
                    "labels": ["backend", "bug"],
                    "updated": "2026-08-21T10:00:00.000+0000"
                  }
                }]}
                """)
        }

        let issue = try #require(
            try await client.search(jql: "x", pageToken: nil, pageSize: 1).issues.first
        )

        #expect(issue.key == "PROJ-1")
        #expect(issue.summary == "Fix the parser")
        #expect(issue.description == "It drops the last line.")
        #expect(issue.status == "In Progress")
        #expect(issue.assignee == "Galymzhan A")
        #expect(issue.labels == ["backend", "bug"])
        #expect(issue.updated == Date(timeIntervalSince1970: 1_787_306_400))
        #expect(issue.raw?.contains("Fix the parser") == true)
    }

    // Cloud returns descriptions as a document tree, not a string. Storing the tree verbatim
    // would put JSON into the agent's context instead of the task's description.
    @Test("a Cloud rich-text description is flattened to something readable")
    func parsesAtlassianDocumentFormat() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/search/jql", json: """
                {"issues":[{
                  "key": "PROJ-1",
                  "fields": {
                    "summary": "S",
                    "description": {
                      "type": "doc",
                      "content": [
                        {"type": "paragraph", "content": [{"type": "text", "text": "First line."}]},
                        {"type": "paragraph", "content": [{"type": "text", "text": "Second line."}]}
                      ]
                    }
                  }
                }]}
                """)
        }

        let issue = try #require(
            try await client.search(jql: "x", pageToken: nil, pageSize: 1).issues.first
        )

        #expect(issue.description?.contains("First line.") == true)
        #expect(issue.description?.contains("Second line.") == true)
        #expect(issue.description?.contains("\"type\"") == false, "not raw JSON")
    }

    @Test("an issue with almost nothing in it still parses")
    func parsesSparseIssue() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/search/jql", json: #"{"issues":[{"key":"PROJ-9","fields":{}}]}"#)
        }

        let issue = try #require(
            try await client.search(jql: "x", pageToken: nil, pageSize: 1).issues.first
        )

        #expect(issue.key == "PROJ-9")
        #expect(issue.summary == "PROJ-9", "falls back to the key rather than being blank")
        #expect(issue.description == nil)
    }

    @Test("an entry with no key is skipped rather than crashing the sync")
    func skipsKeylessIssue() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/search/jql", json: #"{"issues":[{"fields":{}},{"key":"PROJ-1","fields":{}}]}"#)
        }

        let page = try await client.search(jql: "x", pageToken: nil, pageSize: 10)

        #expect(page.issues.map(\.key) == ["PROJ-1"])
    }

    // MARK: - Boards and filters

    @Test("boards are listed across pages")
    func listsBoards() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/rest/agile/1.0/board", json: """
                {"isLast": true, "values": [
                  {"id": 12, "name": "Sprint Board", "type": "scrum",
                   "location": {"projectKey": "PROJ"}}
                ]}
                """)
        }

        let boards = try await client.boards()

        #expect(boards.map(\.name) == ["Sprint Board"])
        #expect(boards.first?.projectKey == "PROJ")
    }

    // Spec §9 step 4: importing a Jira board means fetching its filter's JQL, which is two hops.
    @Test("a board's JQL comes from its filter, in two requests")
    func readsBoardJQL() async throws {
        let (client, http) = self.client {
            $0.stub(path: "/board/12/configuration", json: #"{"filter":{"id":"10100"}}"#)
            $0.stub(path: "/filter/10100", json: #"{"id":"10100","name":"Sprint","jql":"project = PROJ ORDER BY rank"}"#)
        }

        let jql = try await client.jql(forBoard: JiraBoard(id: 12, name: "Sprint Board"))

        #expect(jql == "project = PROJ ORDER BY rank")
        #expect(http.requests.count == 2)
    }

    // Spec §13.11: being able to see a board in Jira does not mean having rights to its filter.
    // That must fail for the one board, not for the whole list.
    @Test("a board whose filter is forbidden fails on its own")
    func forbiddenFilter() async {
        let (client, _) = self.client {
            $0.stub(path: "/board/12/configuration", json: #"{"filter":{"id":"10100"}}"#)
            $0.stub(path: "/filter/10100", status: 403, json: #"{"errorMessages":["No permission"]}"#)
        }

        await #expect(throws: JiraError.notPermitted(detail: "No permission")) {
            try await client.jql(forBoard: JiraBoard(id: 12, name: "Sprint Board"))
        }
    }

    @Test("saved filters are read")
    func readsSavedFilters() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/filter/my", json: """
                [{"id":"10100","name":"My open bugs","jql":"assignee = currentUser()"}]
                """)
        }

        let filters = try await client.savedFilters()

        #expect(filters.map(\.name) == ["My open bugs"])
        #expect(filters.first?.jql == "assignee = currentUser()")
    }

    @Test("projects are read")
    func readsProjects() async throws {
        let (client, _) = self.client {
            $0.stub(path: "/project/search", json: """
                {"values":[{"id":"10000","key":"PROJ","name":"Payments"}]}
                """)
        }

        #expect(try await client.projects().map(\.key) == ["PROJ"])
    }

    // MARK: - Secrets

    // Spec §9: the token goes in the Authorization header and nowhere else — not in a URL, not
    // in a body, not in anything that might be logged.
    @Test("the token never appears anywhere but the Authorization header")
    func tokenStaysInTheHeader() async throws {
        let (client, http) = self.client {
            $0.stub(path: "/search/jql", json: #"{"issues":[]}"#)
            $0.stub(path: "/myself", json: #"{"displayName":"Me"}"#)
        }

        _ = try await client.currentAccount()
        _ = try await client.search(jql: "project = PROJ", pageToken: nil, pageSize: 10)

        for request in http.requests {
            #expect(!request.url.absoluteString.contains("secret-token"))
            let body = request.body.map { String(decoding: $0, as: UTF8.self) } ?? ""
            #expect(!body.contains("secret-token"))
        }
    }

    @Test("credentials do not print their own token")
    func credentialsAreRedacted() {
        let credentials = JiraCredentials(email: "me@acme.com", apiToken: "secret-token")

        #expect(!"\(credentials)".contains("secret-token"))
        #expect(!String(describing: credentials).contains("secret-token"))
    }

    // Tokens copied out of a browser routinely carry whitespace, and Jira rejects them with a
    // 401 that looks exactly like a wrong token.
    @Test("whitespace around the token is trimmed")
    func trimsCredentials() {
        let credentials = JiraCredentials(email: "  me@acme.com \n", apiToken: " secret-token\n")

        #expect(credentials.email == "me@acme.com")
        #expect(credentials.apiToken == "secret-token")
    }
}

@Suite("Board columns and subtask parents")
struct JiraStructureTests {

    private func client(_ configure: (FakeHTTPClient) -> Void) -> (JiraRESTClient, FakeHTTPClient) {
        let http = FakeHTTPClient()
        configure(http)
        return (
            JiraRESTClient(
                site: JiraSite(
                    baseURL: URL(string: "https://acme.atlassian.net")!,
                    deployment: .cloud
                ),
                credentials: JiraCredentials(email: "me@acme.com", apiToken: "t"),
                http: http
            ),
            http
        )
    }

    // Without this a mirrored board opens with To Do / In Progress / Done and every Jira issue
    // lands in a column of its own, so the board reflects nothing.
    @Test("a board's columns come from its own configuration")
    func readsBoardColumns() async throws {
        let (client, _) = client {
            $0.stub(path: "/board/12/configuration", json: """
                {"columnConfig": {"columns": [
                  {"name": "To Do", "statuses": [{"id": "10000"}, {"id": "10001"}]},
                  {"name": "In Progress", "statuses": [{"id": "3"}]},
                  {"name": "Done", "statuses": [{"id": "10002"}]}
                ]}}
                """)
            $0.stub(path: "/rest/api/3/status", json: """
                [{"id":"10000","name":"Backlog"},
                 {"id":"10001","name":"Selected for Development"},
                 {"id":"3","name":"In Progress"},
                 {"id":"10002","name":"Done"}]
                """)
        }

        let columns = try await client.columns(forBoard: JiraBoard(id: 12, name: "Sprint"))

        #expect(columns.map(\.name) == ["To Do", "In Progress", "Done"])
        // The grouping is the point: one column, two statuses.
        #expect(columns.first?.statuses == ["Backlog", "Selected for Development"])
    }

    // The configuration names statuses by id and issues carry names, so the two must be joined
    // or the columns would match nothing.
    @Test("status ids are resolved to the names issues actually carry")
    func resolvesStatusNames() async throws {
        let (client, http) = client {
            $0.stub(path: "/board/12/configuration", json: """
                {"columnConfig": {"columns": [{"name": "Doing", "statuses": [{"id": 3}]}]}}
                """)
            $0.stub(path: "/rest/api/3/status", json: #"[{"id":"3","name":"In Progress"}]"#)
        }

        let columns = try await client.columns(forBoard: JiraBoard(id: 12, name: "Sprint"))

        #expect(columns.first?.statuses == ["In Progress"])
        #expect(http.requests(matchingPath: "/status").count == 1, "one request, not one per status")
    }

    @Test("a board with no column configuration yields no columns rather than failing")
    func boardWithoutColumnConfig() async throws {
        let (client, _) = client {
            $0.stub(path: "/board/12/configuration", json: #"{"filter":{"id":"1"}}"#)
        }

        #expect(try await client.columns(forBoard: JiraBoard(id: 12, name: "S")).isEmpty)
    }

    // MARK: - Parents

    @Test("a subtask's parent is read from the search result")
    func readsParentFromSearch() async throws {
        let (client, _) = client {
            $0.stub(path: "/search/jql", json: """
                {"issues":[{
                  "key": "PROJ-2",
                  "fields": {
                    "summary": "Add the endpoint",
                    "parent": {"key": "PROJ-1", "fields": {"summary": "Payments API v2"}}
                  }
                }]}
                """)
        }

        let issue = try #require(
            try await client.search(jql: "x", pageToken: nil, pageSize: 10).issues.first
        )

        #expect(issue.parentKey == "PROJ-1")
        #expect(issue.parentSummary == "Payments API v2")
        #expect(issue.isSubtask)
    }

    @Test("the parent field is among the fields requested")
    func requestsParentField() async throws {
        let (client, http) = client { $0.stub(path: "/search/jql", json: #"{"issues":[]}"#) }

        _ = try await client.search(jql: "x", pageToken: nil, pageSize: 10)

        let body = try JSONSerialization.jsonObject(with: http.requests.first!.body!) as! [String: Any]
        #expect((body["fields"] as? [String])?.contains("parent") == true)
    }

    // Jira's inline parent never carries a description, and the description is where the context
    // is — so it has to be fetched separately.
    @Test("a parent can be fetched on its own, with its description")
    func fetchesParentIssue() async throws {
        let (client, _) = client {
            $0.stub(path: "/rest/api/3/issue/PROJ-1", json: """
                {"key":"PROJ-1","fields":{"summary":"Payments API v2",
                 "description":"Replace the old billing integration."}}
                """)
        }

        let parent = try #require(try await client.issue(key: "PROJ-1"))

        #expect(parent.summary == "Payments API v2")
        #expect(parent.description == "Replace the old billing integration.")
    }

    // A parent in a project the account cannot see must not fail the whole sync.
    @Test("a parent that cannot be read comes back as nothing, not as an error")
    func missingParentIsNotAnError() async throws {
        let (client, _) = client { $0.stub(path: "/rest/api/3/issue/PROJ-1", status: 404) }

        #expect(try await client.issue(key: "PROJ-1") == nil)
    }
}
