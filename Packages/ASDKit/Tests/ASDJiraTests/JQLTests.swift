import Foundation
import Testing
@testable import ASDJira

@Suite("JQL")
struct JQLTests {
    private static let since = Date(timeIntervalSince1970: 1_787_000_000)
    private static let stamp = "2026/08/17 20:53"

    private func incremental(_ jql: String) -> String {
        JQL.addingIncrementalClause(to: jql, since: Self.since)
    }

    // The trap this function exists for. Appending to the end produces
    // `... ORDER BY created AND updated >= ...`, which Jira rejects — and only on boards whose
    // JQL happens to be sorted, so it looks intermittent.
    @Test("the incremental clause goes before ORDER BY, never after it")
    func insertsBeforeOrderBy() {
        let result = incremental("project = PROJ ORDER BY created DESC")

        #expect(result == "(project = PROJ) AND updated >= \"\(Self.stamp)\" ORDER BY created DESC")
    }

    @Test("a query with no ordering just gains the clause")
    func withoutOrderBy() {
        #expect(incremental("project = PROJ")
            == "(project = PROJ) AND updated >= \"\(Self.stamp)\"")
    }

    @Test("an empty query becomes the clause on its own")
    func emptyQuery() {
        #expect(incremental("   ") == "updated >= \"\(Self.stamp)\"")
    }

    @Test("a query that is only an ordering keeps it")
    func onlyOrdering() {
        #expect(incremental("ORDER BY updated DESC")
            == "updated >= \"\(Self.stamp)\" ORDER BY updated DESC")
    }

    @Test("the existing condition is parenthesised, so OR cannot swallow the clause")
    func parenthesisesExistingCondition() {
        let result = incremental("project = A OR project = B")

        #expect(result.hasPrefix("(project = A OR project = B) AND"))
    }

    @Test("ORDER BY is matched whatever its case", arguments: ["order by", "Order By", "ORDER BY"])
    func caseInsensitiveOrderBy(ordering: String) {
        let result = incremental("project = PROJ \(ordering) created")

        #expect(result.contains("AND updated >= "))
        #expect(result.hasSuffix("\(ordering) created"))
    }

    // A summary containing the words would otherwise be mistaken for an ordering clause and the
    // query would be cut in half.
    @Test("ORDER BY inside a quoted string is not an ordering clause")
    func ignoresQuotedOrderBy() {
        let result = incremental("summary ~ \"order by tuesday\"")

        #expect(result == "(summary ~ \"order by tuesday\") AND updated >= \"\(Self.stamp)\"")
    }

    @Test("a word merely ending in 'order by' is not matched")
    func requiresWordBoundary() {
        let result = incremental("summary ~ reorder byte")

        #expect(result.hasPrefix("(summary ~ reorder byte) AND"))
    }

    @Test("the timestamp is minute precision, which is what Jira accepts")
    func timestampFormat() {
        #expect(incremental("project = PROJ").contains("\"\(Self.stamp)\""))
        // Seconds would be rejected by Jira.
        #expect(!incremental("project = PROJ").contains(":53:"))
    }

    // MARK: - Presets

    @Test("no presets still yields a valid, sorted query")
    func emptyPresets() {
        #expect(JQL.build(from: JQL.Presets()) == "ORDER BY updated DESC")
    }

    @Test("each preset contributes its own clause")
    func fullPresets() {
        let jql = JQL.build(
            from: JQL.Presets(
                project: "PROJ",
                onlyMine: true,
                onlyOpen: true,
                updatedWithinDays: 30
            )
        )

        #expect(jql == "project = PROJ AND assignee = currentUser() AND statusCategory != Done "
            + "AND updated >= -30d ORDER BY updated DESC")
    }

    @Test("a project key with a space is quoted")
    func quotesAwkwardProject() {
        let jql = JQL.build(from: JQL.Presets(project: "My Project"))

        #expect(jql.hasPrefix("project = \"My Project\""))
    }

    @Test("a zero or negative day count is ignored rather than producing nonsense")
    func ignoresNonPositiveDays() {
        // Checking for the clause itself, not for the word: the default ordering is
        // `ORDER BY updated DESC`, so "updated" appears either way.
        #expect(!JQL.build(from: JQL.Presets(updatedWithinDays: 0)).contains("updated >="))
        #expect(!JQL.build(from: JQL.Presets(updatedWithinDays: -5)).contains("updated >="))
    }

    // The presets and the incremental clause have to compose: a board built from presets is
    // synced incrementally like any other.
    @Test("a preset query survives being made incremental")
    func presetsComposeWithIncremental() {
        let jql = JQL.build(from: JQL.Presets(project: "PROJ", onlyOpen: true))

        let result = incremental(jql)

        #expect(result == "(project = PROJ AND statusCategory != Done) AND "
            + "updated >= \"\(Self.stamp)\" ORDER BY updated DESC")
    }
}
