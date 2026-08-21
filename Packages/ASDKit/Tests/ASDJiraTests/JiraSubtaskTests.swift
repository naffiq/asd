import Foundation
import Testing
@testable import ASDJira

@Suite("Subtasks carry their parent's context")
struct JiraSubtaskTests {

    private func subtask(
        summary: String = "Add the endpoint",
        description: String? = "Return 200 with the payload.",
        parentSummary: String? = "Payments API v2",
        parentDescription: String? = "Replace the old billing integration."
    ) -> JiraIssue {
        JiraIssue(
            key: "PROJ-2",
            summary: summary,
            description: description,
            parentKey: "PROJ-1",
            parentSummary: parentSummary,
            parentDescription: parentDescription
        )
    }

    // The context that matters usually lives on the parent, not on the subtask, so the parent
    // comes first in both the title and the description.
    @Test("a subtask's title is the parent's, then its own")
    func composedSummary() {
        #expect(subtask().composedSummary == "Payments API v2 - Add the endpoint")
    }

    @Test("a subtask's description is the parent's, then its own")
    func composedDescription() {
        let composed = subtask().composedDescription

        #expect(composed?.hasPrefix("Replace the old billing integration.") == true)
        #expect(composed?.hasSuffix("Return 200 with the payload.") == true)
        #expect(composed?.contains("---") == true, "the two are visibly separate")
    }

    @Test("an ordinary issue is left exactly as it is")
    func ordinaryIssueIsUnchanged() {
        let issue = JiraIssue(key: "PROJ-1", summary: "Fix it", description: "Broken.")

        #expect(issue.composedSummary == "Fix it")
        #expect(issue.composedDescription == "Broken.")
        #expect(!issue.isSubtask)
    }

    @Test("a subtask whose parent has no description keeps only its own")
    func parentWithoutDescription() {
        let issue = subtask(parentDescription: nil)

        #expect(issue.composedSummary == "Payments API v2 - Add the endpoint")
        #expect(issue.composedDescription == "Return 200 with the payload.")
    }

    @Test("a subtask with no description of its own keeps the parent's")
    func subtaskWithoutDescription() {
        #expect(subtask(description: nil).composedDescription
            == "Replace the old billing integration.")
    }

    @Test("neither having a description yields nothing, not an empty separator")
    func neitherHasDescription() {
        #expect(subtask(description: nil, parentDescription: nil).composedDescription == nil)
    }

    @Test("blank descriptions count as absent", arguments: ["", "   ", "\n"])
    func blankDescriptionsAreAbsent(blank: String) {
        let issue = subtask(description: blank, parentDescription: blank)

        #expect(issue.composedDescription == nil)
    }

    // A parent the account cannot see leaves the subtask syncing on its own rather than failing.
    @Test("a subtask whose parent could not be read still has a usable title")
    func unresolvedParent() {
        let issue = JiraIssue(key: "PROJ-2", summary: "Add the endpoint", parentKey: "PROJ-1")

        #expect(issue.isSubtask)
        #expect(issue.composedSummary == "Add the endpoint")
    }
}
