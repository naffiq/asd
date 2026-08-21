import ASDCore
import Foundation

/// The one `JiraAPI` implementation, covering both deployments.
///
/// The two dialects differ only in a handful of paths and in how search pages, so they share
/// everything else rather than being two near-identical classes.
public struct JiraRESTClient: JiraAPI {
    public let site: JiraSite
    private let credentials: JiraCredentials
    private let http: any HTTPClienting

    public init(site: JiraSite, credentials: JiraCredentials, http: any HTTPClienting) {
        self.site = site
        self.credentials = credentials
        self.http = http
    }

    /// Cloud dropped `/rest/api/3/search` entirely; v2 is what Server/DC speaks.
    private var apiVersion: String { site.deployment == .cloud ? "3" : "2" }

    // MARK: - Account

    public func currentAccount() async throws -> JiraAccount {
        let json = try await getJSON(path: "/rest/api/\(apiVersion)/myself", resource: "")

        guard let displayName = json["displayName"] as? String else {
            throw JiraError.malformedResponse(detail: "no displayName in /myself")
        }
        return JiraAccount(
            accountID: json["accountId"] as? String ?? json["key"] as? String,
            displayName: displayName,
            emailAddress: json["emailAddress"] as? String,
            avatarURL: (json["avatarUrls"] as? [String: Any])?["48x48"] as? String
        )
    }

    // MARK: - Search

    public func search(
        jql: String,
        pageToken: String? = nil,
        pageSize: Int = 50
    ) async throws -> JiraIssuePage {
        site.deployment == .cloud
            ? try await searchCloud(jql: jql, pageToken: pageToken, pageSize: pageSize)
            : try await searchServer(jql: jql, pageToken: pageToken, pageSize: pageSize)
    }

    /// Cursor pagination against `/search/jql`. `fields` is mandatory here, and there is no
    /// `total` in the response any more — hence `approximateCount` as a separate call.
    private func searchCloud(
        jql: String,
        pageToken: String?,
        pageSize: Int
    ) async throws -> JiraIssuePage {
        var body: [String: Any] = [
            "jql": jql,
            "maxResults": pageSize,
            "fields": JiraFields.wanted,
        ]
        if let pageToken { body["nextPageToken"] = pageToken }

        let json = try await postJSON(
            path: "/rest/api/3/search/jql",
            body: body,
            resource: "the search"
        )

        return JiraIssuePage(
            issues: parseIssues(json["issues"]),
            nextPageToken: json["nextPageToken"] as? String
        )
    }

    /// Offset pagination against the classic endpoint. The token is the offset, written out as a
    /// string so both dialects fit one signature.
    private func searchServer(
        jql: String,
        pageToken: String?,
        pageSize: Int
    ) async throws -> JiraIssuePage {
        let startAt = Int(pageToken ?? "0") ?? 0
        let json = try await postJSON(
            path: "/rest/api/2/search",
            body: [
                "jql": jql,
                "startAt": startAt,
                "maxResults": pageSize,
                "fields": JiraFields.wanted,
            ],
            resource: "the search"
        )

        let issues = parseIssues(json["issues"])
        let total = json["total"] as? Int ?? 0
        let consumed = startAt + issues.count

        return JiraIssuePage(
            issues: issues,
            nextPageToken: consumed < total && !issues.isEmpty ? String(consumed) : nil
        )
    }

    public func approximateCount(jql: String) async throws -> Int {
        guard site.deployment == .cloud else {
            // Server still returns `total`, so one page of size zero answers the question.
            let json = try await postJSON(
                path: "/rest/api/2/search",
                body: ["jql": jql, "maxResults": 0, "fields": [String]()],
                resource: "the search"
            )
            return json["total"] as? Int ?? 0
        }

        let json = try await postJSON(
            path: "/rest/api/3/search/approximate-count",
            body: ["jql": jql],
            resource: "the search"
        )
        return json["count"] as? Int ?? 0
    }

    // MARK: - Boards, filters, projects

    public func boards() async throws -> [JiraBoard] {
        var boards: [JiraBoard] = []
        var startAt = 0

        while true {
            let json = try await getJSON(
                path: "/rest/agile/1.0/board",
                query: [URLQueryItem(name: "startAt", value: String(startAt)),
                        URLQueryItem(name: "maxResults", value: "50")],
                resource: "the board list"
            )
            let values = json["values"] as? [[String: Any]] ?? []
            boards += values.compactMap(parseBoard)

            let isLast = json["isLast"] as? Bool ?? true
            guard !isLast, !values.isEmpty else { break }
            startAt += values.count
        }
        return boards
    }

    /// A board's JQL lives on its filter, which is two hops: configuration, then the filter.
    public func jql(forBoard board: JiraBoard) async throws -> String {
        let filterID: Int
        if let known = board.filterID {
            filterID = known
        } else {
            let configuration = try await getJSON(
                path: "/rest/agile/1.0/board/\(board.id)/configuration",
                resource: "the board configuration"
            )
            guard let filter = configuration["filter"] as? [String: Any],
                  let id = intValue(filter["id"])
            else {
                throw JiraError.malformedResponse(detail: "board \(board.id) has no filter")
            }
            filterID = id
        }

        let filter = try await getJSON(
            path: "/rest/api/\(apiVersion)/filter/\(filterID)",
            resource: "the board's filter"
        )
        guard let jql = filter["jql"] as? String else {
            throw JiraError.malformedResponse(detail: "filter \(filterID) has no jql")
        }
        return jql
    }

    /// The board's own columns, with each column's statuses resolved to their names.
    ///
    /// The configuration lists statuses by id, and issues carry status *names*, so the two are
    /// joined here — otherwise a mirrored board's columns would never match anything.
    public func columns(forBoard board: JiraBoard) async throws -> [JiraBoardColumn] {
        let configuration = try await getJSON(
            path: "/rest/agile/1.0/board/\(board.id)/configuration",
            resource: "the board configuration"
        )
        guard let columnConfig = configuration["columnConfig"] as? [String: Any],
              let columns = columnConfig["columns"] as? [[String: Any]]
        else { return [] }

        let namesByID = try await statusNamesByID()

        return columns.compactMap { column in
            guard let name = column["name"] as? String else { return nil }
            let statuses = (column["statuses"] as? [[String: Any]] ?? [])
                .compactMap { intValue($0["id"]).map(String.init) ?? $0["id"] as? String }
                .compactMap { namesByID[$0] }
            return JiraBoardColumn(name: name, statuses: statuses)
        }
    }

    /// Every status on the site, by id. One request, and the only way to turn the ids in a board
    /// configuration into the names issues actually carry.
    private func statusNamesByID() async throws -> [String: String] {
        let data = try await getRaw(path: "/rest/api/\(apiVersion)/status", resource: "the statuses")
        let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []

        var names: [String: String] = [:]
        for status in array {
            guard let name = status["name"] as? String else { continue }
            if let id = status["id"] as? String { names[id] = name }
            if let id = intValue(status["id"]) { names[String(id)] = name }
        }
        return names
    }

    public func issue(key: String) async throws -> JiraIssue? {
        do {
            let json = try await getJSON(
                path: "/rest/api/\(apiVersion)/issue/\(key)",
                query: [URLQueryItem(name: "fields", value: JiraFields.wanted.joined(separator: ","))],
                resource: "issue \(key)"
            )
            return parseIssue(json)
        } catch JiraError.notFound {
            // A parent the account cannot see is not an error worth failing a sync over.
            return nil
        }
    }

    public func savedFilters() async throws -> [JiraFilter] {
        let data = try await getRaw(
            path: "/rest/api/\(apiVersion)/filter/my",
            resource: "your saved filters"
        )
        let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return array.compactMap { filter in
            guard let id = intValue(filter["id"]),
                  let name = filter["name"] as? String,
                  let jql = filter["jql"] as? String
            else { return nil }
            return JiraFilter(id: id, name: name, jql: jql)
        }
    }

    public func projects() async throws -> [JiraProject] {
        let json = try await getJSON(
            path: "/rest/api/\(apiVersion)/project/search",
            query: [URLQueryItem(name: "maxResults", value: "100")],
            resource: "the project list"
        )
        let values = json["values"] as? [[String: Any]] ?? []
        return values.compactMap { project in
            guard let id = project["id"] as? String ?? intValue(project["id"]).map(String.init),
                  let key = project["key"] as? String,
                  let name = project["name"] as? String
            else { return nil }
            return JiraProject(id: id, key: key, name: name)
        }
    }

    // MARK: - Parsing

    private func parseIssues(_ value: Any?) -> [JiraIssue] {
        (value as? [[String: Any]] ?? []).compactMap(parseIssue)
    }

    func parseIssue(_ json: [String: Any]) -> JiraIssue? {
        guard let key = json["key"] as? String else { return nil }
        let fields = json["fields"] as? [String: Any] ?? [:]

        let parent = fields["parent"] as? [String: Any]
        let parentFields = parent?["fields"] as? [String: Any]

        return JiraIssue(
            key: key,
            summary: fields["summary"] as? String ?? key,
            description: Self.plainText(from: fields["description"]),
            status: (fields["status"] as? [String: Any])?["name"] as? String,
            assignee: (fields["assignee"] as? [String: Any])?["displayName"] as? String,
            labels: fields["labels"] as? [String] ?? [],
            updated: (fields["updated"] as? String).flatMap(Self.parseTimestamp),
            parentKey: parent?["key"] as? String,
            parentSummary: parentFields?["summary"] as? String,
            // Jira's inline parent never carries a description; it is filled in from a separate
            // fetch when one is needed.
            parentDescription: Self.plainText(from: parentFields?["description"]),
            raw: (try? JSONSerialization.data(withJSONObject: fields))
                .map { String(decoding: $0, as: UTF8.self) }
        )
    }

    private func parseBoard(_ json: [String: Any]) -> JiraBoard? {
        guard let id = intValue(json["id"]), let name = json["name"] as? String else { return nil }
        let location = json["location"] as? [String: Any]
        return JiraBoard(
            id: id,
            name: name,
            type: json["type"] as? String,
            projectKey: location?["projectKey"] as? String
        )
    }

    /// Cloud returns descriptions as Atlassian Document Format; Server returns plain text or
    /// wiki markup. Walking the ADF tree for its text is the only way to get something readable
    /// into the agent's context.
    static func plainText(from value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        guard let document = value as? [String: Any] else { return nil }

        var pieces: [String] = []
        collectText(from: document, into: &pieces)
        let joined = pieces.joined()
        return joined.isEmpty ? nil : joined
    }

    private static func collectText(from node: [String: Any], into pieces: inout [String]) {
        if let text = node["text"] as? String { pieces.append(text) }
        if node["type"] as? String == "paragraph", !pieces.isEmpty { pieces.append("\n") }
        for child in node["content"] as? [[String: Any]] ?? [] {
            collectText(from: child, into: &pieces)
        }
    }

    static func parseTimestamp(_ value: String) -> Date? {
        for formatter in timestampFormatters {
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    /// Jira writes `2026-08-21T10:00:00.000+0000`; some deployments omit the milliseconds.
    private static let timestampFormatters: [DateFormatter] = ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ"]
        .map { format in
            let formatter = DateFormatter()
            formatter.dateFormat = format
            formatter.locale = Locale(identifier: "en_US_POSIX")
            return formatter
        }

    /// Jira is inconsistent about whether ids are numbers or strings.
    func intValue(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? String).flatMap(Int.init)
    }

    // MARK: - Transport

    private func getJSON(
        path: String,
        query: [URLQueryItem] = [],
        resource: String
    ) async throws -> [String: Any] {
        let data = try await getRaw(path: path, query: query, resource: resource)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JiraError.malformedResponse(detail: "\(path) did not return an object")
        }
        return json
    }

    private func getRaw(
        path: String,
        query: [URLQueryItem] = [],
        resource: String
    ) async throws -> Data {
        try await send(
            HTTPRequest(method: .get, url: url(path: path, query: query), headers: headers()),
            resource: resource
        )
    }

    private func postJSON(
        path: String,
        body: [String: Any],
        resource: String
    ) async throws -> [String: Any] {
        let data = try await send(
            HTTPRequest(
                method: .post,
                url: url(path: path),
                headers: headers(contentType: true),
                body: try JSONSerialization.data(withJSONObject: body)
            ),
            resource: resource
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JiraError.malformedResponse(detail: "\(path) did not return an object")
        }
        return json
    }

    private func send(_ request: HTTPRequest, resource: String) async throws -> Data {
        let response: HTTPResponse
        do {
            response = try await http.send(request)
        } catch let transport as HTTPTransportError {
            throw JiraErrorMapper.error(for: transport)
        }

        if let error = JiraErrorMapper.error(for: response, resource: resource) { throw error }
        return response.body
    }

    private func url(path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(
            url: site.baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = query.isEmpty ? nil : query
        return components?.url ?? site.baseURL.appendingPathComponent(path)
    }

    private func headers(contentType: Bool = false) -> [String: String] {
        var headers = [
            "Authorization": credentials.basicAuthorizationHeader,
            "Accept": "application/json",
        ]
        if contentType { headers["Content-Type"] = "application/json" }
        return headers
    }
}
