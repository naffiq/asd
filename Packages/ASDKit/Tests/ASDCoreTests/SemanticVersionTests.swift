import Testing
@testable import ASDCore

@Suite("SemanticVersion")
struct SemanticVersionTests {

    @Test(
        "reads the version out of real tool output",
        arguments: [
            ("2.1.238 (Claude Code)", [2, 1, 238]),
            ("tmux 3.5a", [3, 5]),
            ("git version 2.39.5 (Apple Git-154)", [2, 39, 5]),
            ("Version: 2.46.0", [2, 46, 0]),
            ("v1.2.3", [1, 2, 3]),
            ("3", [3]),
            ("  2.1.238  \n", [2, 1, 238]),
        ]
    )
    func parsesToolOutput(input: String, expected: [Int]) {
        #expect(SemanticVersion(parsing: input)?.components == expected)
    }

    @Test("returns nil when there is no version to find", arguments: ["", "no numbers here", "   "])
    func returnsNilWithoutDigits(input: String) {
        #expect(SemanticVersion(parsing: input) == nil)
    }

    // Lexical comparison would put 2.1.9 above 2.1.238 and silently warn about a current install.
    @Test("compares numerically, not lexically")
    func comparesNumerically() {
        #expect(SemanticVersion(2, 1, 9) < SemanticVersion(2, 1, 238))
        #expect(SemanticVersion(2, 0, 0) < SemanticVersion(2, 1, 0))
        #expect(SemanticVersion(1, 99, 99) < SemanticVersion(2, 0, 0))
    }

    @Test("missing trailing components count as zero")
    func padsMissingComponents() {
        #expect(SemanticVersion([3]) < SemanticVersion([3, 1]))
        #expect(!(SemanticVersion([3]) < SemanticVersion([3, 0, 0])))
        #expect(SemanticVersion([3, 0]) == SemanticVersion([3, 0]))
        #expect(SemanticVersion([2, 1, 238]) >= SemanticVersion(2, 0, 0))
    }

    @Test("prints back in dotted form")
    func describes() {
        #expect(SemanticVersion([2, 1, 238]).description == "2.1.238")
        #expect(SemanticVersion([3, 5]).description == "3.5")
    }
}
