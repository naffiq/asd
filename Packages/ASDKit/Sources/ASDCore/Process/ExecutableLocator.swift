import Foundation

/// Resolves a binary name to an absolute path.
///
/// Needed because an app launched from Finder inherits a bare `PATH`
/// (`/usr/bin:/bin:/usr/sbin:/sbin`) that contains neither Homebrew nor `~/.local/bin`. Shelling
/// out to `which` would inherit the same bare `PATH` and lie in exactly the same way, so the
/// search list is assembled explicitly.
public struct ExecutableLocator: Sendable {
    public let searchPaths: [String]
    private let probe: any FileProbing

    public init(searchPaths: [String], probe: any FileProbing = SystemFileSystem()) {
        self.searchPaths = searchPaths
        self.probe = probe
    }

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        probe: any FileProbing = SystemFileSystem()
    ) {
        self.init(
            searchPaths: Self.defaultSearchPaths(
                environment: environment,
                homeDirectory: homeDirectory
            ),
            probe: probe
        )
    }

    /// Absolute path to `name`, or `nil` if no search directory holds an executable by that name.
    /// A `name` that is already an absolute path is validated but not searched for.
    public func locate(_ name: String) -> String? {
        if name.hasPrefix("/") {
            return probe.isExecutableFile(atPath: name) ? name : nil
        }
        for directory in searchPaths {
            let candidate = (directory as NSString).appendingPathComponent(name)
            if probe.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// `PATH` first — the user's own ordering wins — then the directories a developer machine
    /// almost certainly has but a Finder-launched app cannot see.
    public static func defaultSearchPaths(
        environment: [String: String],
        homeDirectory: String
    ) -> [String] {
        let fromPath = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let wellKnown = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(homeDirectory)/.local/bin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.volta/bin",
            "\(homeDirectory)/.nvm/versions/node",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]

        var seen = Set<String>()
        return (fromPath + wellKnown).filter { path in
            guard !path.isEmpty, path != "/" else { return false }
            return seen.insert(path).inserted
        }
    }
}
