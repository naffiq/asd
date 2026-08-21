import ASDCore
import Foundation
import Testing
@testable import ASDJira

@Suite("Jira errors")
struct JiraErrorTests {

    private func error(status: Int, json: String = "{}", headers: [String: String] = [:]) -> JiraError? {
        JiraErrorMapper.error(
            for: HTTPResponse(statusCode: status, headers: headers, body: Data(json.utf8)),
            resource: "the board"
        )
    }

    @Test("a successful response is not an error")
    func successIsNotAnError() {
        #expect(error(status: 200) == nil)
        #expect(error(status: 204) == nil)
    }

    // Spec §9 step 3: these four need different next steps, so they must be told apart.
    @Test("a wrong token is reported as a wrong token")
    func unauthorized() {
        #expect(error(status: 401) == .invalidCredentials)
    }

    @Test("a permissions problem is not confused with a wrong token")
    func forbidden() {
        let result = error(status: 403, json: #"{"errorMessages":["You do not have permission"]}"#)

        #expect(result == .notPermitted(detail: "You do not have permission"))
    }

    @Test("a 404 on a named resource means that thing is gone")
    func notFound() {
        #expect(error(status: 404) == .notFound(resource: "the board"))
    }

    @Test("a 404 with nothing named means the address is not a Jira")
    func notJira() {
        let result = JiraErrorMapper.error(
            for: HTTPResponse(statusCode: 404),
            resource: ""
        )

        #expect(result == .notJira)
    }

    @Test("rate limiting carries the delay the server asked for")
    func rateLimited() {
        #expect(error(status: 429, headers: ["Retry-After": "42"]) == .rateLimited(retryAfter: 42))
        #expect(error(status: 429) == .rateLimited(retryAfter: nil))
    }

    @Test("the Retry-After header is read whatever its casing")
    func retryAfterCasing() {
        #expect(error(status: 429, headers: ["retry-after": "7"]) == .rateLimited(retryAfter: 7))
    }

    // Jira's own message names the position of a JQL syntax error, which is far more useful than
    // anything the app could write.
    @Test("a rejected query carries Jira's own explanation")
    func invalidQuery() {
        let result = error(
            status: 400,
            json: #"{"errorMessages":["Error in the JQL Query: Expecting operator but got 'foo'."]}"#
        )

        #expect(result == .invalidQuery(message: "Error in the JQL Query: Expecting operator but got 'foo'."))
    }

    @Test("field-level errors are read too")
    func fieldErrors() {
        let result = error(status: 400, json: #"{"errors":{"jql":"is not valid"}}"#)

        #expect(result == .invalidQuery(message: "jql: is not valid"))
    }

    @Test("a body that is not JSON does not stop the error being reported")
    func unreadableBody() {
        #expect(error(status: 500, json: "<html>oops</html>")
            == .serverError(status: 500, detail: nil))
    }

    @Test("transport failures map to their own cases")
    func transportErrors() {
        #expect(JiraErrorMapper.error(for: .cannotReachHost("nodename nor servname"))
            == .unreachable(detail: "nodename nor servname"))
        #expect(JiraErrorMapper.error(for: .timedOut) == .timedOut)
    }

    // Spec §9: a revoked token breaks every board on the connection at once, so the error belongs
    // on the connection and is fixed in one place rather than repeated on each board.
    @Test("errors know whether they belong to the connection or to one request")
    func connectionLevelErrors() {
        #expect(JiraError.invalidCredentials.isConnectionLevel)
        #expect(JiraError.unreachable(detail: "").isConnectionLevel)
        #expect(JiraError.notJira.isConnectionLevel)
        #expect(!JiraError.notPermitted(detail: nil).isConnectionLevel)
        #expect(!JiraError.invalidQuery(message: "").isConnectionLevel)
    }

    @Test("errors know whether retrying could help")
    func transientErrors() {
        #expect(JiraError.rateLimited(retryAfter: nil).isTransient)
        #expect(JiraError.timedOut.isTransient)
        #expect(JiraError.serverError(status: 503, detail: nil).isTransient)
        #expect(!JiraError.invalidCredentials.isTransient)
        #expect(!JiraError.invalidQuery(message: "").isTransient)
    }

    @Test("every error reads as a sentence, not as a case name")
    func everyErrorHasAMessage() {
        // Realistic payloads: `invalidQuery` passes Jira's own wording through unchanged, which
        // is the point of it, so a one-character stand-in would be testing the stand-in.
        let all: [JiraError] = [
            .invalidCredentials,
            .notPermitted(detail: nil),
            .notJira,
            .notFound(resource: "The board"),
            .rateLimited(retryAfter: 5),
            .serverError(status: 500, detail: nil),
            .unreachable(detail: "nodename nor servname provided"),
            .timedOut,
            .invalidQuery(message: "Error in the JQL Query: Expecting operator but got 'foo'."),
            .malformedResponse(detail: "unexpected end of data"),
        ]

        for error in all {
            let message = error.errorDescription ?? ""
            #expect(!message.isEmpty, "\(error) has nothing to show the user")
            #expect(message.contains(" "), "\(error) is not a sentence")
        }
    }
}
