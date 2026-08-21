import Foundation

/// "Can we safely read and rewrite this JSON file?"
///
/// Used for `~/.claude/settings.json`, which the app merges its hook entries into. Finding out at
/// merge time that the file is unparseable or read-only would mean discovering it while the user
/// is trying to start an agent — and the merge must never overwrite a file it cannot parse.
public struct JSONFileCheck: EnvironmentCheck {
    public let id: String
    public let title: String
    public let path: String
    /// A file that does not exist yet is fine as long as its directory is writable — we create it.
    public let createIfMissing: Bool

    private let fileSystem: any FileSystemReading

    public init(
        id: String,
        title: String,
        path: String,
        createIfMissing: Bool = true,
        fileSystem: any FileSystemReading = SystemFileSystem()
    ) {
        self.id = id
        self.title = title
        self.path = path
        self.createIfMissing = createIfMissing
        self.fileSystem = fileSystem
    }

    public func run() async -> CheckResult {
        let directory = (path as NSString).deletingLastPathComponent

        guard fileSystem.fileExists(atPath: path) else {
            guard createIfMissing else {
                return CheckResult(status: .failed, summary: "missing", detail: path)
            }
            guard fileSystem.isWritable(atPath: directory) else {
                return CheckResult(
                    status: .failed,
                    summary: "directory is not writable",
                    detail: "\(directory) must be writable so the file can be created.",
                    remedy: Remedy(
                        title: "Show in Finder",
                        action: .instructions("Grant write access to \(directory).")
                    )
                )
            }
            return CheckResult(
                status: .ok,
                summary: "will be created",
                detail: "\(path) does not exist yet; it is created when hooks are installed."
            )
        }

        guard fileSystem.isWritable(atPath: path) else {
            return CheckResult(
                status: .failed,
                summary: "not writable",
                detail: path,
                remedy: Remedy(
                    title: "Show in Finder",
                    action: .instructions("Grant write access to \(path).")
                )
            )
        }

        guard let data = fileSystem.contents(atPath: path) else {
            return CheckResult(status: .failed, summary: "unreadable", detail: path)
        }

        // An empty file is valid enough — the merge treats it as `{}`.
        if data.isEmpty {
            return CheckResult(status: .ok, summary: "empty", detail: path)
        }

        do {
            let parsed = try JSONSerialization.jsonObject(with: data)
            guard parsed is [String: Any] else {
                return CheckResult(
                    status: .failed,
                    summary: "not a JSON object",
                    detail: "\(path) parses, but its root is not an object."
                )
            }
        } catch {
            return CheckResult(
                status: .failed,
                summary: "invalid JSON",
                detail: "\(path) cannot be parsed, so it will not be modified: "
                    + "\(error.localizedDescription)",
                remedy: Remedy(
                    title: "Reveal in Finder",
                    action: .instructions("Fix the JSON syntax in \(path), then re-run this check.")
                )
            )
        }

        return CheckResult(status: .ok, summary: "valid", detail: path)
    }
}
