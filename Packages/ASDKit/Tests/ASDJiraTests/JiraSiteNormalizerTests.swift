import Foundation
import Testing
@testable import ASDJira

@Suite("Jira site addresses")
struct JiraSiteNormalizerTests {

    // Spec §9 step 1: accept whatever the user pasted. Every one of these is something a person
    // plausibly copies out of a browser.
    @Test(
        "anything recognisable becomes the same base address",
        arguments: [
            "acme.atlassian.net",
            "https://acme.atlassian.net",
            "https://acme.atlassian.net/",
            "  https://acme.atlassian.net  ",
            "https://acme.atlassian.net/jira/software/projects/PROJ/boards/12",
            "https://acme.atlassian.net/browse/PROJ-1",
            "ACME.ATLASSIAN.NET",
            "https://acme.atlassian.net?foo=bar#baz",
        ]
    )
    func normalizesToBaseURL(input: String) throws {
        let site = try JiraSiteNormalizer.normalize(input)

        #expect(site.baseURL.absoluteString == "https://acme.atlassian.net")
    }

    @Test("a bare host is assumed to be https")
    func addsScheme() throws {
        #expect(try JiraSiteNormalizer.normalize("jira.example.com").baseURL.scheme == "https")
    }

    // A self-hosted instance on the local network may genuinely be plain HTTP.
    @Test("an explicit http address is left alone")
    func keepsExplicitHTTP() throws {
        let site = try JiraSiteNormalizer.normalize("http://jira.internal.example.com")

        #expect(site.baseURL.absoluteString == "http://jira.internal.example.com")
    }

    @Test("credentials pasted into the URL are stripped, never kept")
    func stripsCredentials() throws {
        let site = try JiraSiteNormalizer.normalize("https://me:secret@acme.atlassian.net")

        #expect(!site.baseURL.absoluteString.contains("secret"))
        #expect(site.baseURL.absoluteString == "https://acme.atlassian.net")
    }

    @Test("nothing usable is refused rather than guessed at", arguments: ["", "   ", "not a host", "https://"])
    func refusesNonsense(input: String) {
        #expect(throws: JiraSiteNormalizer.Failure.self) {
            try JiraSiteNormalizer.normalize(input)
        }
    }

    // MARK: - Deployment

    @Test(
        "an atlassian.net address is Cloud",
        arguments: ["acme.atlassian.net", "https://acme.atlassian.net/browse/X-1"]
    )
    func detectsCloud(input: String) throws {
        #expect(try JiraSiteNormalizer.normalize(input).deployment == .cloud)
    }

    @Test("anything else is assumed to be Server or Data Center")
    func assumesServerOtherwise() throws {
        #expect(try JiraSiteNormalizer.normalize("jira.acme.com").deployment == .server)
        #expect(try JiraSiteNormalizer.normalize("https://issues.internal").deployment == .server)
    }
}
