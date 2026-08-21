import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

@Suite("JSONFileCheck")
struct JSONFileCheckTests {
    private static let path = "/Users/someone/.claude/settings.json"
    private static let directory = "/Users/someone/.claude"

    private func makeCheck(fileSystem: StubFileSystem) -> JSONFileCheck {
        JSONFileCheck(
            id: "claude.settings",
            title: "Claude Code settings",
            path: Self.path,
            fileSystem: fileSystem
        )
    }

    @Test("a valid settings file passes")
    func validFilePasses() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(textFiles: [Self.path: #"{"hooks": {}}"#])
        ).run()

        #expect(result.status == .ok)
        #expect(result.summary == "valid")
    }

    @Test("a file that does not exist yet is fine when its directory is writable")
    func missingFileIsFine() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(directories: [Self.directory])
        ).run()

        #expect(result.status == .ok)
        #expect(result.summary == "will be created")
    }

    @Test("a missing file in a read-only directory blocks")
    func missingFileInReadOnlyDirectoryBlocks() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(directories: [Self.directory], writablePaths: [])
        ).run()

        #expect(result.status == .failed)
        #expect(result.summary == "directory is not writable")
    }

    @Test("an empty file is treated as an empty object")
    func emptyFileIsFine() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(textFiles: [Self.path: ""])
        ).run()

        #expect(result.status == .ok)
        #expect(result.summary == "empty")
    }

    // Spec §13.4: the app merges into a file the user also edits. Discovering it is unparseable
    // at merge time would mean either corrupting it or failing while starting an agent.
    @Test("malformed JSON blocks before anything tries to write to the file")
    func malformedJSONBlocks() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(textFiles: [Self.path: #"{"hooks": {,,}"#])
        ).run()

        #expect(result.status == .failed)
        #expect(result.summary == "invalid JSON")
        #expect(result.detail?.contains("will not be modified") == true)
    }

    @Test("valid JSON that is not an object blocks — settings must be a dictionary")
    func nonObjectRootBlocks() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(textFiles: [Self.path: "[1, 2, 3]"])
        ).run()

        #expect(result.status == .failed)
        #expect(result.summary == "not a JSON object")
    }

    @Test("an existing but read-only file blocks")
    func readOnlyFileBlocks() async {
        let result = await makeCheck(
            fileSystem: StubFileSystem(textFiles: [Self.path: "{}"], writablePaths: [])
        ).run()

        #expect(result.status == .failed)
        #expect(result.summary == "not writable")
    }
}
