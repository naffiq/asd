import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDAgent

/// A filesystem that both reads and records writes, so a merge can be run and then read back.
private final class MemoryFileSystem: FileSystemReading, FileSystemWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data]
    /// Set to make every write fail, for the "the disk said no" case.
    var writeFailure: (any Error)?

    init(files: [String: String] = [:]) {
        self.files = files.mapValues { Data($0.utf8) }
    }

    func text(at path: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return files[path].map { String(decoding: $0, as: UTF8.self) }
    }

    func json(at path: String) -> [String: Any]? {
        guard let data = files[path] else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func fileExists(atPath path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return files[path] != nil
    }

    func isDirectory(atPath path: String) -> Bool { false }
    func isWritable(atPath path: String) -> Bool { true }
    func isExecutableFile(atPath path: String) -> Bool { false }
    func resolvingSymlinks(atPath path: String) -> String { path }

    func contents(atPath path: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return files[path]
    }

    func createDirectory(atPath path: String) throws {}

    func write(_ data: Data, toPath path: String) throws {
        if let writeFailure { throw writeFailure }
        lock.lock(); files[path] = data; lock.unlock()
    }

    func removeItem(atPath path: String) throws {
        lock.lock(); files[path] = nil; lock.unlock()
    }
}

@Suite("Merging hooks into the user's settings")
struct HookSettingsMergerTests {
    private static let path = "/Users/someone/.claude/settings.json"
    private static let endpoint = URL(string: "http://127.0.0.1:51234/asd/v1/hook")!

    private func merger(_ files: [String: String] = [:]) -> (HookSettingsMerger, MemoryFileSystem) {
        let fileSystem = MemoryFileSystem(files: files)
        return (
            HookSettingsMerger(path: Self.path, fileSystem: fileSystem, writer: fileSystem),
            fileSystem
        )
    }

    private func hooks(in fileSystem: MemoryFileSystem) -> [String: Any] {
        fileSystem.json(at: Self.path)?["hooks"] as? [String: Any] ?? [:]
    }

    private func ourHooks(in fileSystem: MemoryFileSystem, event: String) -> [[String: Any]] {
        let matchers = hooks(in: fileSystem)[event] as? [[String: Any]] ?? []
        return matchers.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
            .filter { $0[HookSettingsMerger.markerKey] as? String == HookSettingsMerger.markerValue }
    }

    /// Every hook on an event, ours and the user's alike — what an orphan hides in.
    private func allHooks(in fileSystem: MemoryFileSystem, event: String) -> [[String: Any]] {
        let matchers = hooks(in: fileSystem)[event] as? [[String: Any]] ?? []
        return matchers.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
    }

    /// What the file looks like after something rewrote it and dropped the marker it did not
    /// know: our entry, on our path, pointing at a port that died with the app that wrote it.
    private static func settingsWithOrphan(url: String) -> String {
        """
        {
          "hooks": {
            "SessionStart": [
              { "hooks": [ { "type": "http", "url": "\(url)", "timeout": 5 } ] }
            ]
          }
        }
        """
    }

    // MARK: - Installing

    @Test("a missing settings file is created with just our hooks")
    func createsMissingFile() throws {
        let (merger, fileSystem) = merger()

        let result = try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        #expect(result.didChange)
        #expect(result.eventsInstalled.count == HookEventName.allCases.count)
        #expect(ourHooks(in: fileSystem, event: "SessionStart").count == 1)
    }

    @Test("an empty file is a starting point, not a parse failure")
    func emptyFileIsFine() throws {
        let (merger, fileSystem) = merger([Self.path: ""])

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        #expect(ourHooks(in: fileSystem, event: "Stop").count == 1)
    }

    @Test("every event the app relies on is subscribed to")
    func subscribesToEveryEvent() throws {
        let (merger, fileSystem) = merger()

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        for event in HookEventName.allCases {
            #expect(ourHooks(in: fileSystem, event: event.rawValue).count == 1, "\(event.rawValue)")
        }
    }

    @Test("the entry is an HTTP hook pointing at the endpoint")
    func entryShape() throws {
        let (merger, fileSystem) = merger()

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let hook = try #require(ourHooks(in: fileSystem, event: "SessionStart").first)
        #expect(hook["type"] as? String == "http")
        #expect(hook["url"] as? String == Self.endpoint.absoluteString)
        let headers = hook["headers"] as? [String: String]
        #expect(headers?[HookSettingsMerger.secretHeader] == "s3cret")
    }

    // Spec §13.1: a slow hook slows the agent down, so the CLI is told not to wait long.
    @Test("the entry carries a short timeout")
    func entryHasTimeout() throws {
        let (merger, fileSystem) = merger()

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let hook = try #require(ourHooks(in: fileSystem, event: "Stop").first)
        #expect((hook["timeout"] as? Int ?? 0) <= 5)
    }

    // MARK: - Not destroying the user's file

    // Spec §13.4, the rule this whole type exists for. Everything else in the file is somebody
    // else's configuration.
    @Test("settings the app did not write are left exactly as they were")
    func preservesUnrelatedSettings() throws {
        let (merger, fileSystem) = merger([Self.path: """
            {
              "theme": "dark",
              "effortLevel": "high",
              "permissions": {"defaultMode": "auto"}
            }
            """])

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let settings = try #require(fileSystem.json(at: Self.path))
        #expect(settings["theme"] as? String == "dark")
        #expect(settings["effortLevel"] as? String == "high")
        #expect((settings["permissions"] as? [String: Any])?["defaultMode"] as? String == "auto")
    }

    // The user may already have their own hooks on the very same events.
    @Test("the user's own hooks on the same event survive alongside ours")
    func preservesUserHooks() throws {
        let (merger, fileSystem) = merger([Self.path: """
            {
              "hooks": {
                "SessionStart": [
                  {"hooks": [{"type": "command", "command": "/usr/local/bin/notify"}]}
                ]
              }
            }
            """])

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let matchers = hooks(in: fileSystem)["SessionStart"] as? [[String: Any]] ?? []
        let all = matchers.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        #expect(all.contains { $0["command"] as? String == "/usr/local/bin/notify" })
        #expect(all.contains { $0["type"] as? String == "http" })
    }

    @Test("the user's hooks on other events are untouched")
    func preservesUnrelatedEvents() throws {
        let (merger, fileSystem) = merger([Self.path: """
            {"hooks": {"PreToolUse": [{"matcher": "Bash",
              "hooks": [{"type": "command", "command": "check.sh"}]}]}}
            """])

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let matchers = hooks(in: fileSystem)["PreToolUse"] as? [[String: Any]] ?? []
        #expect(matchers.first?["matcher"] as? String == "Bash")
    }

    // Spec §13.4: a file that cannot be parsed is never rewritten. It is somebody's config, and
    // a "repair" would destroy it.
    @Test("a file that is not valid JSON is refused, and left alone")
    func refusesUnparseableFile() throws {
        let broken = #"{"hooks": {,,}"#
        let (merger, fileSystem) = merger([Self.path: broken])

        #expect(throws: HookSettingsError.self) {
            try merger.install(endpoint: Self.endpoint, secret: "s3cret")
        }
        #expect(fileSystem.text(at: Self.path) == broken, "the file was not touched")
    }

    @Test("a file whose root is not an object is refused too")
    func refusesNonObjectRoot() throws {
        let (merger, fileSystem) = merger([Self.path: "[1, 2, 3]"])

        #expect(throws: HookSettingsError.self) {
            try merger.install(endpoint: Self.endpoint, secret: "s3cret")
        }
        #expect(fileSystem.text(at: Self.path) == "[1, 2, 3]")
    }

    @Test("the previous contents are kept as a backup before anything is written")
    func writesABackup() throws {
        let original = #"{"theme":"dark"}"#
        let (merger, fileSystem) = merger([Self.path: original])

        let result = try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let backup = try #require(result.backupPath)
        #expect(fileSystem.text(at: backup) == original)
    }

    // MARK: - Re-running

    // The port is different at every launch (spec §13.2), so this runs on every start.
    @Test("installing twice leaves one entry, not two")
    func isIdempotent() throws {
        let (merger, fileSystem) = merger()

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")
        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        #expect(ourHooks(in: fileSystem, event: "SessionStart").count == 1)
    }

    @Test("an unchanged install writes nothing at all")
    func unchangedInstallDoesNotWrite() throws {
        let (merger, fileSystem) = merger()
        try merger.install(endpoint: Self.endpoint, secret: "s3cret")
        let after = fileSystem.text(at: Self.path)

        let result = try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        #expect(!result.didChange)
        #expect(fileSystem.text(at: Self.path) == after)
    }

    // The point of §13.2: the port moves, so the entry has to be found by its mark rather than
    // by its URL, or every launch leaves another orphan behind.
    @Test("a new port replaces the old entry instead of adding another")
    func newPortReplacesOldEntry() throws {
        let (merger, fileSystem) = merger()
        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let moved = URL(string: "http://127.0.0.1:59999/asd/v1/hook")!
        let result = try merger.install(endpoint: moved, secret: "s3cret")

        #expect(result.didChange)
        let ours = ourHooks(in: fileSystem, event: "SessionStart")
        #expect(ours.count == 1)
        #expect(ours.first?["url"] as? String == moved.absoluteString)
    }

    @Test("a rotated secret is written through")
    func newSecretIsWritten() throws {
        let (merger, fileSystem) = merger()
        try merger.install(endpoint: Self.endpoint, secret: "old")

        try merger.install(endpoint: Self.endpoint, secret: "new")

        let hook = try #require(ourHooks(in: fileSystem, event: "Stop").first)
        #expect((hook["headers"] as? [String: String])?[HookSettingsMerger.secretHeader] == "new")
    }

    @Test("whether our hooks are installed can be asked")
    func reportsInstallation() throws {
        let (merger, _) = merger()

        #expect(try merger.isInstalled(endpoint: Self.endpoint) == false)
        try merger.install(endpoint: Self.endpoint, secret: "s3cret")
        #expect(try merger.isInstalled(endpoint: Self.endpoint))

        // A different port is not the same installation — that is what triggers the rewrite.
        #expect(try merger.isInstalled(endpoint: URL(string: "http://127.0.0.1:1/x")!) == false)
    }

    // MARK: - Removing

    @Test("uninstalling takes ours out and leaves the user's behind")
    func uninstallLeavesUserHooks() throws {
        let (merger, fileSystem) = merger([Self.path: """
            {
              "theme": "dark",
              "hooks": {
                "SessionStart": [
                  {"hooks": [{"type": "command", "command": "/usr/local/bin/notify"}]}
                ]
              }
            }
            """])
        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let result = try merger.uninstall()

        #expect(result.didChange)
        #expect(ourHooks(in: fileSystem, event: "SessionStart").isEmpty)
        let matchers = hooks(in: fileSystem)["SessionStart"] as? [[String: Any]] ?? []
        let all = matchers.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        #expect(all.contains { $0["command"] as? String == "/usr/local/bin/notify" })
        #expect(fileSystem.json(at: Self.path)?["theme"] as? String == "dark")
    }

    // An empty `hooks` object left behind would be harmless but untidy; leaving the key at all
    // suggests something is still installed.
    @Test("uninstalling from a file that only had ours leaves no empty scaffolding")
    func uninstallCleansUp() throws {
        let (merger, fileSystem) = merger([Self.path: #"{"theme":"dark"}"#])
        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        try merger.uninstall()

        let settings = try #require(fileSystem.json(at: Self.path))
        #expect(settings["hooks"] == nil)
        #expect(settings["theme"] as? String == "dark")
    }

    @Test("uninstalling when nothing is installed changes nothing")
    func uninstallWithoutInstall() throws {
        let (merger, _) = merger([Self.path: #"{"theme":"dark"}"#])

        #expect(try merger.uninstall().didChange == false)
    }

    @Test("uninstalling refuses an unparseable file too")
    func uninstallRefusesBrokenFile() throws {
        let (merger, fileSystem) = merger([Self.path: "{ broken"])

        #expect(throws: HookSettingsError.self) { try merger.uninstall() }
        #expect(fileSystem.text(at: Self.path) == "{ broken")
    }

    // MARK: - Failure

    @Test("a write that fails is reported rather than silently skipped")
    func writeFailureIsReported() throws {
        let (merger, fileSystem) = merger()
        fileSystem.writeFailure = HookSettingsError.cannotWrite(path: Self.path, detail: "read-only")

        #expect(throws: HookSettingsError.self) {
            try merger.install(endpoint: Self.endpoint, secret: "s3cret")
        }
    }

    // MARK: - Secrets

    // The secret authenticates the hook to the receiver. It has to be in the file for the CLI to
    // send it, but it must not be guessable, and it must not be logged.
    @Test("the secret appears only in the header of our own entry")
    func secretIsOnlyInOurHeader() throws {
        let (merger, fileSystem) = merger()

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let text = try #require(fileSystem.text(at: Self.path))
        #expect(text.components(separatedBy: "s3cret").count - 1 == HookEventName.allCases.count)
        #expect(!Self.endpoint.absoluteString.contains("s3cret"))
    }

    // MARK: - Entries that lost their marker

    // The settings file is Claude Code's too, and rewriting it drops the `__asd` key it does not
    // know about. Recognised by the marker alone, such an entry can never be replaced or removed
    // again: it sits there aimed at a dead port, and every `claude` on the machine is refused a
    // connection on every tool call. Seen in the wild, and one is added per launch.
    @Test("an entry that lost its marker is still ours, and is replaced")
    func orphanedEntryIsReplaced() throws {
        let orphan = "http://127.0.0.1:49710/asd/v1/hook"
        let (merger, fileSystem) = merger([Self.path: Self.settingsWithOrphan(url: orphan)])

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let installed = allHooks(in: fileSystem, event: "SessionStart")
        #expect(installed.count == 1, "the orphan was left behind: \(installed)")
        #expect(installed.first?["url"] as? String == Self.endpoint.absoluteString)
    }

    @Test("an entry that lost its marker is taken out on uninstall")
    func orphanedEntryIsUninstalled() throws {
        let orphan = "http://127.0.0.1:49710/asd/v1/hook"
        let (merger, fileSystem) = merger([Self.path: Self.settingsWithOrphan(url: orphan)])

        let result = try merger.uninstall()

        #expect(result.didChange)
        #expect(allHooks(in: fileSystem, event: "SessionStart").isEmpty)
    }

    // The port is the part that is ignored; the host is not. Someone else's hook is someone
    // else's, whatever path they chose.
    @Test("a hook on another host is not ours, whatever its path")
    func aRemoteHookOnTheSamePathSurvives() throws {
        let theirs = "https://example.com/asd/v1/hook"
        let (merger, fileSystem) = merger([Self.path: Self.settingsWithOrphan(url: theirs)])

        try merger.install(endpoint: Self.endpoint, secret: "s3cret")

        let urls = allHooks(in: fileSystem, event: "SessionStart").compactMap { $0["url"] as? String }
        #expect(urls.contains(theirs), "someone else's hook was removed: \(urls)")
        #expect(urls.contains(Self.endpoint.absoluteString))
    }

    @Test("a local hook of the user's own is not ours either")
    func aLocalHookOnAnotherPathSurvives() throws {
        let theirs = "http://127.0.0.1:49710/their/own/hook"
        let (merger, fileSystem) = merger([Self.path: Self.settingsWithOrphan(url: theirs)])

        try merger.uninstall()

        let urls = allHooks(in: fileSystem, event: "SessionStart").compactMap { $0["url"] as? String }
        #expect(urls == [theirs])
    }
}
