import Testing
@testable import ASDCore

@Suite("PromptBuilder")
struct PromptBuilderTests {

    private var full: PromptContext {
        PromptContext(
            taskKey: "PROJ-1",
            title: "Fix the parser",
            description: "It drops the last line when the file has no trailing newline.",
            acceptanceCriteria: "- The last line is kept\n- A test covers it",
            comments: ["Reproduced on 2.3", "Probably in the tokenizer"],
            branch: "feature/PROJ-1",
            repositoryName: "api",
            workingDirectory: "/dev/worktrees/PROJ-1",
            externalURL: "https://acme.atlassian.net/browse/PROJ-1",
            note: "Start with the failing test."
        )
    }

    @Test("a fully populated task renders every section, in order")
    func fullContext() {
        let output = PromptBuilder.build(full)

        #expect(output == """
            # PROJ-1: Fix the parser

            It drops the last line when the file has no trailing newline.

            ## Acceptance criteria

            - The last line is kept
            - A test covers it

            ## Recent comments

            - Reproduced on 2.3
            - Probably in the tokenizer

            ## Environment

            - Branch: `feature/PROJ-1`
            - Repository: api
            - Working directory: `/dev/worktrees/PROJ-1`
            - Source: https://acme.atlassian.net/browse/PROJ-1

            ## Note from the user

            Start with the failing test.

            """)
    }

    // The whole point: an agent launched from a card knows what the card says.
    @Test("a bare local task still carries its title and description")
    func minimalContext() {
        let output = PromptBuilder.build(
            PromptContext(title: "Fix the parser", description: "It drops the last line.")
        )

        #expect(output == """
            # Task: Fix the parser

            It drops the last line.

            """)
    }

    @Test("a task with only a title renders just the heading")
    func titleOnly() {
        #expect(PromptBuilder.build(PromptContext(title: "Fix the parser"))
            == "# Task: Fix the parser\n")
    }

    // An empty heading reads as "there are no acceptance criteria", when the truth is that this
    // source does not carry them. Absent beats empty.
    @Test("sections with nothing in them are left out entirely")
    func emptySectionsAreOmitted() {
        let output = PromptBuilder.build(
            PromptContext(
                title: "Fix the parser",
                description: "   ",
                acceptanceCriteria: "",
                comments: [],
                branch: nil,
                note: "  \n "
            )
        )

        #expect(output == "# Task: Fix the parser\n")
        #expect(!output.contains("Acceptance"))
        #expect(!output.contains("Environment"))
        #expect(!output.contains("Note"))
    }

    @Test("blank comments are dropped rather than rendered as empty bullets")
    func blankCommentsAreDropped() {
        let output = PromptBuilder.build(
            PromptContext(title: "T", comments: ["  ", "real comment", ""])
        )

        #expect(output.contains("- real comment"))
        #expect(!output.contains("- \n"))
    }

    @Test("a comment list that is entirely blank produces no section at all")
    func allBlankCommentsProduceNoSection() {
        let output = PromptBuilder.build(PromptContext(title: "T", comments: ["  ", ""]))

        #expect(!output.contains("Recent comments"))
    }

    @Test("the key is used when there is one, and skipped when there is not")
    func headingWithAndWithoutKey() {
        #expect(PromptBuilder.build(PromptContext(taskKey: "PROJ-1", title: "T"))
            .hasPrefix("# PROJ-1: T"))
        #expect(PromptBuilder.build(PromptContext(taskKey: "  ", title: "T"))
            .hasPrefix("# Task: T"))
    }

    @Test("a task with no usable title still produces a valid heading")
    func blankTitle() {
        #expect(PromptBuilder.build(PromptContext(title: "   ")) == "# Task: Untitled task\n")
    }

    @Test("only the environment lines that have values are rendered")
    func partialEnvironment() {
        let output = PromptBuilder.build(
            PromptContext(title: "T", branch: "feature/x", repositoryName: nil)
        )

        #expect(output.contains("- Branch: `feature/x`"))
        #expect(!output.contains("Repository"))
    }

    @Test("surrounding whitespace is trimmed out of every field")
    func trimsValues() {
        let output = PromptBuilder.build(
            PromptContext(taskKey: " PROJ-1 ", title: " T ", description: "\n  body  \n")
        )

        #expect(output == "# PROJ-1: T\n\nbody\n")
    }

    @Test("the output always ends with exactly one newline")
    func endsWithSingleNewline() {
        for context in [full, PromptContext(title: "T")] {
            let output = PromptBuilder.build(context)
            #expect(output.hasSuffix("\n"))
            #expect(!output.hasSuffix("\n\n"))
        }
    }

    // Recorded on the session, so a change to the built-in template is traceable afterwards.
    @Test("the template carries a version")
    func templateIsVersioned() {
        #expect(PromptBuilder.version >= 1)
    }
}
