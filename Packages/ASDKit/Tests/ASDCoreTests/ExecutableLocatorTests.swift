import Testing
@testable import ASDCore

/// In-memory stand-in for the filesystem: a set of paths that are executable files.
private struct StubProbe: FileProbing {
    var executables: Set<String>
    func isExecutableFile(atPath path: String) -> Bool { executables.contains(path) }
}

@Suite("ExecutableLocator")
struct ExecutableLocatorTests {

    @Test("finds a binary in the first search path that contains it")
    func findsInFirstMatchingDirectory() {
        let locator = ExecutableLocator(
            searchPaths: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"],
            probe: StubProbe(executables: ["/usr/local/bin/tmux", "/usr/bin/tmux"])
        )
        #expect(locator.locate("tmux") == "/usr/local/bin/tmux")
    }

    @Test("returns nil when the binary is nowhere on the search path")
    func returnsNilWhenMissing() {
        let locator = ExecutableLocator(
            searchPaths: ["/usr/bin"],
            probe: StubProbe(executables: ["/usr/bin/git"])
        )
        #expect(locator.locate("tmux") == nil)
    }

    @Test("accepts an absolute path directly, without searching")
    func acceptsAbsolutePath() {
        let locator = ExecutableLocator(
            searchPaths: [],
            probe: StubProbe(executables: ["/opt/custom/claude"])
        )
        #expect(locator.locate("/opt/custom/claude") == "/opt/custom/claude")
        #expect(locator.locate("/opt/custom/missing") == nil)
    }

    @Test("a directory that merely exists is not a match — it must be an executable file")
    func requiresExecutableFile() {
        let locator = ExecutableLocator(
            searchPaths: ["/usr/bin"],
            probe: StubProbe(executables: [])
        )
        #expect(locator.locate("tmux") == nil)
    }

    // A GUI app launched from Finder gets PATH=/usr/bin:/bin:/usr/sbin:/sbin — Homebrew and
    // ~/.local/bin are absent. Finding nothing there is the single most likely way onboarding
    // reports a false "not installed", so the well-known directories are always appended.
    @Test("default search paths cover Homebrew and ~/.local/bin even with a bare GUI PATH")
    func defaultPathsCoverGUILaunch() {
        let paths = ExecutableLocator.defaultSearchPaths(
            environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
            homeDirectory: "/Users/someone"
        )
        #expect(paths.contains("/opt/homebrew/bin"))
        #expect(paths.contains("/usr/local/bin"))
        #expect(paths.contains("/Users/someone/.local/bin"))
    }

    @Test("PATH entries take precedence over the well-known fallbacks")
    func pathEntriesComeFirst() {
        let paths = ExecutableLocator.defaultSearchPaths(
            environment: ["PATH": "/my/tools:/usr/bin"],
            homeDirectory: "/Users/someone"
        )
        #expect(paths.first == "/my/tools")
        #expect(paths.firstIndex(of: "/usr/bin")! < paths.firstIndex(of: "/opt/homebrew/bin")!)
    }

    @Test("missing PATH still yields a usable search list")
    func missingPathStillWorks() {
        let paths = ExecutableLocator.defaultSearchPaths(
            environment: [:],
            homeDirectory: "/Users/someone"
        )
        #expect(paths.contains("/opt/homebrew/bin"))
        #expect(paths.contains("/usr/bin"))
    }

    @Test("search paths are deduplicated, keeping the earliest occurrence")
    func deduplicates() {
        let paths = ExecutableLocator.defaultSearchPaths(
            environment: ["PATH": "/usr/bin:/opt/homebrew/bin:/usr/bin"],
            homeDirectory: "/Users/someone"
        )
        #expect(paths.filter { $0 == "/usr/bin" }.count == 1)
        #expect(paths.filter { $0 == "/opt/homebrew/bin" }.count == 1)
    }

    @Test("empty PATH segments are ignored rather than probing the filesystem root")
    func ignoresEmptySegments() {
        let paths = ExecutableLocator.defaultSearchPaths(
            environment: ["PATH": "/usr/bin::/bin:"],
            homeDirectory: "/Users/someone"
        )
        #expect(!paths.contains(""))
        #expect(!paths.contains("/"))
    }
}
