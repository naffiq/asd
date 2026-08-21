import Testing
@testable import ASDCore

private let home = "/Users/someone"

private func workspace(_ name: String, _ path: String) -> WorkspaceReference {
    WorkspaceReference(id: name.lowercased(), name: name, repoPath: path)
}

private func resolve(
    userChoice: String? = nil,
    taskOverride: String? = nil,
    taskWorkspace: WorkspaceReference? = nil,
    boardWorkspace: WorkspaceReference? = nil,
    boardTitle: String? = nil,
    globalWorkspace: WorkspaceReference? = nil,
    existingSessionPaths: [String] = []
) -> WorkingDirectoryOutcome {
    WorkingDirectoryResolver(homeDirectory: home).resolve(
        WorkingDirectoryInputs(
            userChoice: userChoice,
            taskWorkingDirectoryOverride: taskOverride,
            taskWorkspace: taskWorkspace,
            boardDefaultWorkspace: boardWorkspace,
            boardTitle: boardTitle,
            globalDefaultWorkspace: globalWorkspace,
            existingSessionPaths: existingSessionPaths
        )
    )
}

@Suite("WorkingDirectoryResolver")
struct WorkingDirectoryResolverTests {

    // MARK: - The chain, most specific first (spec §5)

    @Test("the user's choice in the launch dialog beats everything else")
    func userChoiceWins() {
        let outcome = resolve(
            userChoice: "/tmp/scratch",
            taskOverride: "/dev/override",
            taskWorkspace: workspace("Task WS", "/dev/task-ws"),
            boardWorkspace: workspace("Board WS", "/dev/board-ws"),
            globalWorkspace: workspace("Global", "/dev/global")
        )

        #expect(outcome.path == "/tmp/scratch")
        #expect(outcome.resolution?.source == .userChoice)
    }

    @Test("the task's explicit path beats its workspace")
    func taskOverrideBeatsWorkspace() {
        let outcome = resolve(
            taskOverride: "/dev/override",
            taskWorkspace: workspace("Task WS", "/dev/task-ws"),
            boardWorkspace: workspace("Board WS", "/dev/board-ws")
        )

        #expect(outcome.path == "/dev/override")
        #expect(outcome.resolution?.source == .taskOverride)
    }

    @Test("the task's workspace beats the board's default")
    func taskWorkspaceBeatsBoardDefault() {
        let outcome = resolve(
            taskWorkspace: workspace("Task WS", "/dev/task-ws"),
            boardWorkspace: workspace("Board WS", "/dev/board-ws"),
            globalWorkspace: workspace("Global", "/dev/global")
        )

        #expect(outcome.path == "/dev/task-ws")
        #expect(outcome.resolution?.source == .taskWorkspace(workspaceName: "Task WS"))
    }

    @Test("the board's default beats the global default")
    func boardDefaultBeatsGlobal() {
        let outcome = resolve(
            boardWorkspace: workspace("Board WS", "/dev/board-ws"),
            boardTitle: "PROJ",
            globalWorkspace: workspace("Global", "/dev/global")
        )

        #expect(outcome.path == "/dev/board-ws")
        #expect(outcome.resolution?.source == .boardDefault(workspaceName: "Board WS", boardTitle: "PROJ"))
    }

    @Test("the global default is used when nothing more specific exists")
    func globalDefaultIsLast() {
        let outcome = resolve(globalWorkspace: workspace("Global", "/dev/global"))

        #expect(outcome.path == "/dev/global")
        #expect(outcome.resolution?.source == .globalDefault(workspaceName: "Global"))
    }

    // MARK: - Provenance

    // Spec §5: "the user must not have to guess where the agent will open." Every resolution
    // carries a label explaining which rule produced it.
    @Test("each source explains itself in one line")
    func provenanceIsHumanReadable() {
        #expect(resolve(userChoice: "/tmp/x").resolution?.provenance == "chosen for this session")
        #expect(resolve(taskOverride: "/tmp/x").resolution?.provenance == "path set on this task")
        #expect(
            resolve(taskWorkspace: workspace("API", "/dev/api")).resolution?.provenance
                == "workspace API, set on this task"
        )
        #expect(
            resolve(boardWorkspace: workspace("API", "/dev/api"), boardTitle: "PROJ")
                .resolution?.provenance == "default of board PROJ: workspace API"
        )
        #expect(
            resolve(globalWorkspace: workspace("API", "/dev/api")).resolution?.provenance
                == "global default: workspace API"
        )
    }

    @Test("a board with no title still explains itself")
    func boardWithoutTitle() {
        let outcome = resolve(boardWorkspace: workspace("API", "/dev/api"))

        #expect(outcome.resolution?.provenance == "board default: workspace API")
    }

    // MARK: - Nothing found (spec §13.13)

    // The single most dangerous failure mode: silently falling back to the home directory would
    // start an agent with access to the entire home folder.
    @Test("nothing configured asks the user instead of guessing")
    func nothingConfiguredAsks() {
        let outcome = resolve()

        #expect(outcome == .needsUserChoice)
        #expect(outcome.path == nil)
    }

    @Test("the home directory is never invented as a fallback")
    func neverFallsBackToHome() {
        let outcome = resolve()

        #expect(outcome.path != home)
        #expect(outcome.path == nil)
    }

    // MARK: - Empty and whitespace values

    // A workspace saved with a blank path, or an override the user cleared, must not win the
    // chain and resolve the agent to an empty path.
    @Test("blank values are treated as absent, not as a match", arguments: ["", "   ", "\n", "\t "])
    func blankValuesAreAbsent(blank: String) {
        let outcome = resolve(
            userChoice: blank,
            taskOverride: blank,
            boardWorkspace: workspace("Board WS", "/dev/board-ws")
        )

        #expect(outcome.path == "/dev/board-ws")
    }

    @Test("a workspace with a blank repo path is skipped in favour of the next rule")
    func blankWorkspacePathIsSkipped() {
        let outcome = resolve(
            taskWorkspace: workspace("Broken", "  "),
            boardWorkspace: workspace("Board WS", "/dev/board-ws")
        )

        #expect(outcome.path == "/dev/board-ws")
    }

    @Test("everything blank asks the user")
    func allBlankAsks() {
        #expect(resolve(userChoice: "", taskOverride: "  ") == .needsUserChoice)
    }

    // MARK: - Path normalisation

    @Test("a tilde the user typed is expanded")
    func expandsTilde() {
        #expect(resolve(userChoice: "~/dev/api").path == "/Users/someone/dev/api")
        #expect(resolve(userChoice: "~").path == home)
    }

    @Test("surrounding whitespace is trimmed — pasted paths often carry it")
    func trimsWhitespace() {
        #expect(resolve(userChoice: "  /dev/api  ").path == "/dev/api")
    }

    @Test("a trailing slash is dropped so paths compare equal")
    func dropsTrailingSlash() {
        #expect(resolve(userChoice: "/dev/api/").path == "/dev/api")
        #expect(resolve(userChoice: "/").path == "/")
    }

    // MARK: - Warnings

    // Resolving *to* the home directory is legal if the user asked for it explicitly, but it is
    // never silent: an agent there can reach everything.
    @Test("choosing the home directory itself is allowed but warned about")
    func warnsAboutHomeDirectory() {
        let outcome = resolve(userChoice: home)

        #expect(outcome.path == home)
        #expect(outcome.resolution?.warnings == [.isHomeDirectory])
    }

    @Test("a path inside the home directory is ordinary and unremarkable")
    func doesNotWarnAboutPathsInsideHome() {
        let outcome = resolve(userChoice: "\(home)/dev/api")

        #expect(outcome.resolution?.warnings.isEmpty == true)
    }

    // Spec §5: "warn in one line, do not block."
    @Test("resolving somewhere new while the task has sessions elsewhere warns without blocking")
    func warnsAboutSessionsElsewhere() {
        let outcome = resolve(
            userChoice: "/dev/new-place",
            existingSessionPaths: ["/dev/old-place", "/dev/older-place"]
        )

        #expect(outcome.path == "/dev/new-place")
        #expect(
            outcome.resolution?.warnings
                == [.existingSessionsElsewhere(paths: ["/dev/old-place", "/dev/older-place"])]
        )
    }

    @Test("no warning when the resolved path is where the existing sessions already are")
    func noWarningWhenPathMatchesExistingSessions() {
        let outcome = resolve(
            userChoice: "/dev/same-place",
            existingSessionPaths: ["/dev/same-place"]
        )

        #expect(outcome.resolution?.warnings.isEmpty == true)
    }

    @Test("existing session paths are compared after normalisation, not as raw strings")
    func comparesSessionPathsNormalised() {
        let outcome = resolve(
            userChoice: "/dev/same-place/",
            existingSessionPaths: ["/dev/same-place"]
        )

        #expect(outcome.resolution?.warnings.isEmpty == true)
    }

    @Test("duplicate session paths are reported once")
    func deduplicatesSessionPaths() {
        let outcome = resolve(
            userChoice: "/dev/new",
            existingSessionPaths: ["/dev/old", "/dev/old/", "/dev/old"]
        )

        #expect(
            outcome.resolution?.warnings == [.existingSessionsElsewhere(paths: ["/dev/old"])]
        )
    }

    @Test("both warnings can apply at once")
    func warningsCombine() {
        let outcome = resolve(userChoice: home, existingSessionPaths: ["/dev/old"])

        #expect(outcome.resolution?.warnings.count == 2)
        #expect(outcome.resolution?.warnings.contains(.isHomeDirectory) == true)
    }
}
