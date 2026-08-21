import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDAgent

/// Runs the merge against a copy of the real `~/.claude/settings.json` on this machine.
///
/// The hermetic tests use settings files this project invented. This one proves the merge
/// survives the file the user actually has — whatever is in it — which is the only version that
/// matters (spec §13.4). Nothing here writes to the real file: everything happens on a copy.
@Suite("Merging into a copy of the real settings", .tags(.contract))
struct HookSettingsMergerContractTests {
    private static let endpoint = URL(string: "http://127.0.0.1:51234/asd/v1/hook")!

    /// A copy of the user's settings in a throwaway directory.
    private func copyOfRealSettings() throws -> (path: String, original: String, cleanUp: () -> Void)? {
        let real = HookSettingsMerger.defaultPath()
        guard let data = FileManager.default.contents(atPath: real) else { return nil }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("settings.json").path
        try data.write(to: URL(fileURLWithPath: path))

        return (
            path,
            String(decoding: data, as: UTF8.self),
            { try? FileManager.default.removeItem(at: directory) }
        )
    }

    @Test("the real settings file parses, so the merge would not refuse it")
    func realFileParses() throws {
        let sample = try #require(try copyOfRealSettings(), "no settings file on this machine")
        defer { sample.cleanUp() }

        let merger = HookSettingsMerger(path: sample.path)

        let settings = try merger.read()
        #expect(!settings.isEmpty)
    }

    // The whole point: whatever the user has configured is still there afterwards.
    @Test("every existing setting survives an install")
    func preservesEveryRealSetting() throws {
        let sample = try #require(try copyOfRealSettings())
        defer { sample.cleanUp() }
        let merger = HookSettingsMerger(path: sample.path)
        let before = try merger.read()

        try merger.install(endpoint: Self.endpoint, secret: "contract-secret")

        let after = try merger.read()
        for (key, value) in before where key != "hooks" {
            #expect(
                NSDictionary(dictionary: [key: value])
                    .isEqual(to: [key: after[key] ?? NSNull()]),
                "\(key) changed"
            )
        }
    }

    // Install then uninstall has to be a round trip, or every run leaves residue in a file the
    // app does not own.
    @Test("install then uninstall returns the file to what it was")
    func roundTripsCleanly() throws {
        let sample = try #require(try copyOfRealSettings())
        defer { sample.cleanUp() }
        let merger = HookSettingsMerger(path: sample.path)
        // The running app may already have installed its hooks into the real file, so the
        // baseline is the file *without* them — otherwise this would compare a state that
        // already contains what the round trip is supposed to add and remove.
        try merger.uninstall()
        let before = try merger.read()

        try merger.install(endpoint: Self.endpoint, secret: "contract-secret")
        try merger.uninstall()

        let after = try merger.read()
        #expect(
            NSDictionary(dictionary: before).isEqual(to: after),
            "the file did not come back to its original state"
        )
    }

    @Test("running install at every launch does not accumulate entries")
    func repeatedInstallsDoNotAccumulate() throws {
        let sample = try #require(try copyOfRealSettings())
        defer { sample.cleanUp() }
        let merger = HookSettingsMerger(path: sample.path)

        // Three launches, three different ports — the situation spec §13.2 describes.
        for port in [51234, 52345, 53456] {
            try merger.install(
                endpoint: URL(string: "http://127.0.0.1:\(port)/asd/v1/hook")!,
                secret: "contract-secret"
            )
        }

        let hooks = try merger.read()["hooks"] as? [String: Any] ?? [:]
        for (event, value) in hooks {
            let ours = (value as? [[String: Any]] ?? [])
                .flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
                .filter { $0[HookSettingsMerger.markerKey] as? String == HookSettingsMerger.markerValue }
            #expect(ours.count <= 1, "\(event) accumulated \(ours.count) entries")
            #expect(ours.first?["url"] as? String == "http://127.0.0.1:53456/asd/v1/hook")
        }
    }

    @Test("the real file is never written to by these tests")
    func realFileIsUntouched() throws {
        let real = HookSettingsMerger.defaultPath()
        let before = FileManager.default.contents(atPath: real)

        let sample = try #require(try copyOfRealSettings())
        defer { sample.cleanUp() }
        try HookSettingsMerger(path: sample.path)
            .install(endpoint: Self.endpoint, secret: "contract-secret")

        #expect(FileManager.default.contents(atPath: real) == before)
    }
}
