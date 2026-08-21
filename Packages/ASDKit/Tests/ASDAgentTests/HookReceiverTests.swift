import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDAgent

@Suite("Reading a hook request")
struct HTTPRequestReaderTests {

    private func request(
        method: String = "POST",
        path: String = "/asd/v1/hook",
        headers: [String: String] = [:],
        body: String = ""
    ) -> Data {
        var head = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
        head += "Content-Length: \(body.utf8.count)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        return Data(head.utf8) + Data(body.utf8)
    }

    @Test("a complete request is read")
    func readsCompleteRequest() throws {
        let parsed = try #require(
            HTTPRequestReader.parse(request(headers: ["X-ASD-Token": "s"], body: #"{"a":1}"#))
        )

        #expect(parsed.method == "POST")
        #expect(parsed.path == "/asd/v1/hook")
        #expect(parsed.header("X-ASD-Token") == "s")
        #expect(String(decoding: parsed.body, as: UTF8.self) == #"{"a":1}"#)
    }

    // A body arrives in pieces on any real socket. Parsing early would hand the router half a
    // JSON document.
    @Test("a request that is still arriving is not parsed yet")
    func waitsForTheWholeBody() {
        let whole = request(body: #"{"session_id":"abc"}"#)

        for cut in stride(from: 1, to: whole.count, by: 7) {
            let partial = whole.prefix(cut)
            if let parsed = HTTPRequestReader.parse(Data(partial)) {
                #expect(parsed.body.count == 20, "parsed at \(cut) bytes with a short body")
            }
        }
        #expect(HTTPRequestReader.parse(whole) != nil)
    }

    @Test("headers are matched whatever their casing")
    func headerCasing() throws {
        let parsed = try #require(HTTPRequestReader.parse(request(headers: ["x-asd-token": "s"])))

        #expect(parsed.header("X-ASD-Token") == "s")
    }

    @Test("a query string is not part of the path")
    func stripsQuery() throws {
        let parsed = try #require(HTTPRequestReader.parse(request(path: "/asd/v1/hook?x=1")))

        #expect(parsed.path == "/asd/v1/hook")
    }

    @Test("a request with no body at all is still a request")
    func emptyBody() throws {
        let parsed = try #require(HTTPRequestReader.parse(request(method: "GET")))

        #expect(parsed.method == "GET")
        #expect(parsed.body.isEmpty)
    }

    @Test("nothing that is not a request is parsed")
    func rejectsGarbage() {
        #expect(HTTPRequestReader.parse(Data("hello".utf8)) == nil)
        #expect(HTTPRequestReader.parse(Data()) == nil)
    }
}

@Suite("Parsing a hook payload")
struct HookEventTests {

    private func event(_ json: String) throws -> HookEvent {
        try HookEvent.parse(Data(json.utf8))
    }

    @Test("the envelope every event shares is read")
    func parsesEnvelope() throws {
        let parsed = try event("""
            {
              "session_id": "abc-123",
              "hook_event_name": "SessionStart",
              "transcript_path": "/Users/me/.claude/projects/-dev-api/abc-123.jsonl",
              "cwd": "/dev/api",
              "permission_mode": "acceptEdits",
              "reason": "startup"
            }
            """)

        #expect(parsed.sessionID == "abc-123")
        #expect(parsed.event == .sessionStart)
        #expect(parsed.transcriptPath?.hasSuffix("abc-123.jsonl") == true)
        #expect(parsed.cwd == "/dev/api")
        #expect(parsed.reason == "startup")
    }

    // The spec treats every Notification as "waiting for input", but the CLI sends several
    // kinds. Lighting up the menu bar for a session that has just *finished* would be wrong.
    @Test(
        "only notifications that need a person count as waiting",
        arguments: [
            ("permission_prompt", true),
            ("agent_needs_input", true),
            ("idle_prompt", true),
            ("agent_completed", false),
            ("auth_success", false),
        ]
    )
    func waitingNotifications(type: String, isWaiting: Bool) throws {
        let parsed = try event("""
            {"session_id":"s","hook_event_name":"Notification","notification_type":"\(type)"}
            """)

        #expect(parsed.meansWaitingForUser == isWaiting)
    }

    @Test("a Notification with no type is not treated as waiting")
    func notificationWithoutType() throws {
        #expect(try event(#"{"session_id":"s","hook_event_name":"Notification"}"#)
            .meansWaitingForUser == false)
    }

    @Test("no other event counts as waiting, whatever it carries")
    func otherEventsAreNotWaiting() throws {
        #expect(try event(#"{"session_id":"s","hook_event_name":"Stop"}"#)
            .meansWaitingForUser == false)
    }

    // What a card shows without anyone attaching, straight from the event.
    @Test("SessionEnd carries the last thing the agent said")
    func sessionEndCarriesLastMessage() throws {
        let parsed = try event("""
            {"session_id":"s","hook_event_name":"SessionEnd","reason":"clear",
             "last_assistant_message":"Done — the tests pass."}
            """)

        #expect(parsed.lastAssistantMessage == "Done — the tests pass.")
    }

    @Test("the whole payload is kept, for the event log")
    func keepsRawPayload() throws {
        let json = #"{"session_id":"s","hook_event_name":"Stop","extra":{"a":1}}"#

        #expect(try event(json).raw == json)
    }

    @Test("an event with no session id is refused")
    func requiresSessionID() {
        #expect(throws: HookEvent.ParseFailure.missingSessionID) {
            try HookEvent.parse(Data(#"{"hook_event_name":"Stop"}"#.utf8))
        }
    }

    @Test("an event with no name is refused")
    func requiresEventName() {
        #expect(throws: HookEvent.ParseFailure.missingEventName) {
            try HookEvent.parse(Data(#"{"session_id":"s"}"#.utf8))
        }
    }

    @Test("something that is not JSON is refused rather than crashing the listener")
    func refusesNonJSON() {
        #expect(throws: HookEvent.ParseFailure.notAnObject) {
            try HookEvent.parse(Data("<html>".utf8))
        }
    }

    // An unknown event still gets recorded: the log is the only history there is, and a CLI that
    // grows a new event must not make the receiver drop it.
    @Test("an event the app does not know is parsed anyway")
    func unknownEventIsStillParsed() throws {
        let parsed = try event(#"{"session_id":"s","hook_event_name":"SomethingNew"}"#)

        #expect(parsed.name == "SomethingNew")
        #expect(parsed.event == nil)
    }
}
