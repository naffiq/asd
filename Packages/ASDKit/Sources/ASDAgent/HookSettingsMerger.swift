import ASDCore
import Foundation

/// The hook events the app subscribes to (spec §5).
public enum HookEventName: String, Sendable, CaseIterable {
    case sessionStart = "SessionStart"
    case sessionEnd = "SessionEnd"
    case stop = "Stop"
    case notification = "Notification"
    case userPromptSubmit = "UserPromptSubmit"
    case postToolUse = "PostToolUse"
}

public enum HookSettingsError: Error, Equatable {
    /// Spec §13.4: a settings file that cannot be parsed is never rewritten. Someone else's
    /// configuration is at stake, and a "repair" would destroy it.
    case unparseable(path: String, detail: String)
    case notAnObject(path: String)
    case cannotWrite(path: String, detail: String)
}

public struct HookMergeResult: Sendable, Equatable {
    public var didChange: Bool
    /// Where the previous contents were copied, when anything changed.
    public var backupPath: String?
    public var eventsInstalled: [String]

    public init(didChange: Bool, backupPath: String? = nil, eventsInstalled: [String] = []) {
        self.didChange = didChange
        self.backupPath = backupPath
        self.eventsInstalled = eventsInstalled
    }
}

/// Adds the app's HTTP hooks to `~/.claude/settings.json`, and takes them out again.
///
/// The single most dangerous write in the project: the file belongs to the user, already holds
/// their own hooks, and is read by every `claude` they run. Spec §13.4 — only ever add entries,
/// mark them so they can be found later, and never touch a file that fails to parse.
public struct HookSettingsMerger: Sendable {
    /// Marks an entry as this app's, so it can be found and removed without guessing.
    ///
    /// Stored inside the entry rather than inferred from the port, which changes between
    /// launches (§13.2) — matching on something that changes is how you end up with orphans.
    /// It is not the only way an entry is recognised, though; see `isOurs`.
    public static let markerKey = "__asd"
    public static let markerValue = "dev.naffiq.asd"

    private let path: String
    private let fileSystem: any FileSystemReading
    private let writer: any FileSystemWriting

    public init(
        path: String = HookSettingsMerger.defaultPath(),
        fileSystem: any FileSystemReading = SystemFileSystem(),
        writer: any FileSystemWriting = SystemFileSystem()
    ) {
        self.path = path
        self.fileSystem = fileSystem
        self.writer = writer
    }

    public static func defaultPath(home: String = NSHomeDirectory()) -> String {
        "\(home)/.claude/settings.json"
    }

    // MARK: - Installing

    /// Points the app's hooks at `endpoint`, leaving everything else exactly as it was.
    ///
    /// Idempotent, and safe to run at every launch — which it has to be, because the port is
    /// different each time (spec §13.2).
    @discardableResult
    public func install(
        endpoint: URL,
        secret: String,
        events: [HookEventName] = HookEventName.allCases
    ) throws -> HookMergeResult {
        var settings = try read()
        let before = settings

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in events {
            hooks[event.rawValue] = merged(
                existing: hooks[event.rawValue],
                with: entry(endpoint: endpoint, secret: secret)
            )
        }
        settings["hooks"] = hooks

        guard !NSDictionary(dictionary: settings).isEqual(to: before) else {
            return HookMergeResult(didChange: false)
        }

        let backup = try write(settings, backingUp: before)
        return HookMergeResult(
            didChange: true,
            backupPath: backup,
            eventsInstalled: events.map(\.rawValue)
        )
    }

    /// Takes the app's hooks out, leaving the user's own untouched.
    @discardableResult
    public func uninstall() throws -> HookMergeResult {
        var settings = try read()
        let before = settings

        guard var hooks = settings["hooks"] as? [String: Any] else {
            return HookMergeResult(didChange: false)
        }

        for (event, value) in hooks {
            guard var matchers = value as? [[String: Any]] else { continue }
            matchers = matchers.compactMap { matcher in
                var matcher = matcher
                let remaining = (matcher["hooks"] as? [[String: Any]] ?? [])
                    .filter { !isOurs($0) }
                // A matcher that only ever held our hook goes with it; one the user also uses
                // stays, minus ours.
                guard !remaining.isEmpty else { return nil }
                matcher["hooks"] = remaining
                return matcher
            }
            hooks[event] = matchers.isEmpty ? nil : matchers
        }

        settings["hooks"] = hooks.isEmpty ? nil : hooks

        guard !NSDictionary(dictionary: settings).isEqual(to: before) else {
            return HookMergeResult(didChange: false)
        }
        let backup = try write(settings, backingUp: before)
        return HookMergeResult(didChange: true, backupPath: backup)
    }

    /// Whether the app's hooks are installed and pointing at this endpoint.
    public func isInstalled(endpoint: URL) throws -> Bool {
        let settings = try read()
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }

        return hooks.values.contains { value in
            (value as? [[String: Any]] ?? []).contains { matcher in
                (matcher["hooks"] as? [[String: Any]] ?? []).contains { hook in
                    isOurs(hook) && hook["url"] as? String == endpoint.absoluteString
                }
            }
        }
    }

    // MARK: - Building entries

    /// One matcher holding one HTTP hook.
    ///
    /// `allowedEnvVars` is what lets the shared secret reach the request without the token being
    /// written into the settings file itself.
    func entry(endpoint: URL, secret: String) -> [String: Any] {
        [
            "hooks": [
                [
                    "type": "http",
                    "url": endpoint.absoluteString,
                    "headers": [Self.secretHeader: secret],
                    "timeout": 5,
                    Self.markerKey: Self.markerValue,
                ] as [String: Any],
            ],
        ]
    }

    public static let secretHeader = "X-ASD-Token"

    /// Replaces our entry for an event, keeping every other matcher exactly as it was.
    private func merged(existing: Any?, with ours: [String: Any]) -> [[String: Any]] {
        var matchers = existing as? [[String: Any]] ?? []

        // Drop any previous entry of ours — the port in its URL is stale — then add the new one.
        matchers = matchers.compactMap { matcher in
            var matcher = matcher
            let remaining = (matcher["hooks"] as? [[String: Any]] ?? []).filter { !isOurs($0) }
            guard !remaining.isEmpty else { return nil }
            matcher["hooks"] = remaining
            return matcher
        }

        matchers.append(ours)
        return matchers
    }

    /// Whether an entry is this app's.
    ///
    /// The marker is the intended answer, but it cannot be the only one: the settings file is
    /// also Claude Code's own — it holds the theme, the effort level, the permissions — and
    /// rewriting it round-trips the hooks through a schema that does not know `__asd` and drops
    /// it. An entry that loses its marker becomes invisible to both `install` and `uninstall`:
    /// nothing can replace it and nothing can remove it, so it stays in the file pointing at a
    /// port that died with the app that wrote it, and every `claude` on the machine gets a
    /// connection refused on every tool call. Observed in the wild, and they accumulate.
    ///
    /// So the endpoint answers as well. This is not the port matching §13.2 rules out — the port
    /// is exactly the part that is ignored. The path is a constant this app serves and nothing
    /// else does, which makes it as good a signature as the marker and one nobody can strip.
    private func isOurs(_ hook: [String: Any]) -> Bool {
        if hook[Self.markerKey] as? String == Self.markerValue { return true }
        return isOurEndpoint(hook["url"] as? String)
    }

    /// A loopback URL on the receiver's path, whatever port it was left pointing at.
    private func isOurEndpoint(_ urlString: String?) -> Bool {
        guard let urlString, let url = URL(string: urlString) else { return false }
        guard url.path == HookReceiver.path else { return false }
        // Only ever loopback: the receiver never binds anywhere else, and an entry aimed at
        // another host is somebody else's, whatever path it happens to use.
        return ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "")
    }

    // MARK: - Reading and writing

    /// The file as a dictionary. A missing file is an empty one; an unreadable file is refused.
    func read() throws -> [String: Any] {
        guard fileSystem.fileExists(atPath: path), let data = fileSystem.contents(atPath: path)
        else { return [:] }

        // An empty file is a legitimate starting point, not a parse failure.
        guard !data.isEmpty else { return [:] }

        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            // Spec §13.4. Rewriting this would destroy configuration the app did not write.
            throw HookSettingsError.unparseable(path: path, detail: error.localizedDescription)
        }
        guard let object = parsed as? [String: Any] else {
            throw HookSettingsError.notAnObject(path: path)
        }
        return object
    }

    /// Writes the new settings, keeping a copy of the old ones first.
    private func write(_ settings: [String: Any], backingUp previous: [String: Any]) throws -> String? {
        var backupPath: String?
        if fileSystem.fileExists(atPath: path), let existing = fileSystem.contents(atPath: path) {
            backupPath = "\(path).asd-backup"
            try? writer.write(existing, toPath: backupPath!)
        }

        do {
            let data = try JSONSerialization.data(
                withJSONObject: settings,
                options: [.prettyPrinted, .sortedKeys]
            )
            try writer.write(data, toPath: path)
        } catch let error as HookSettingsError {
            throw error
        } catch {
            throw HookSettingsError.cannotWrite(path: path, detail: error.localizedDescription)
        }
        return backupPath
    }
}
