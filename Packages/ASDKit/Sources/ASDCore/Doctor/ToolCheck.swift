import Foundation

/// "Is this command-line tool installed, and is it new enough?"
///
/// Generic on purpose: the parts that know a specific tool — its binary name, its version flag,
/// how to read its version output — are supplied by whichever module owns that tool.
public struct ToolCheck: EnvironmentCheck {
    public let id: String
    public let title: String

    /// Binary name, resolved through the locator rather than assumed to be on `PATH`.
    public let executableName: String
    public let versionArguments: [String]
    /// Below this the check warns. `nil` means any version is fine.
    public let minimumVersion: SemanticVersion?
    /// A missing required tool blocks the app; a missing optional one only warns.
    public let isRequired: Bool
    /// Offered when the tool is absent — typically `brew install <tool>`.
    public let missingRemedy: Remedy?

    private let locator: ExecutableLocator
    private let runner: any ProcessRunning
    private let parseVersion: @Sendable (ProcessResult) -> SemanticVersion?

    public init(
        id: String,
        title: String,
        executableName: String,
        versionArguments: [String] = ["--version"],
        minimumVersion: SemanticVersion? = nil,
        isRequired: Bool = true,
        missingRemedy: Remedy? = nil,
        locator: ExecutableLocator,
        runner: any ProcessRunning,
        parseVersion: @escaping @Sendable (ProcessResult) -> SemanticVersion? = {
            SemanticVersion(parsing: $0.trimmedOutput)
        }
    ) {
        self.id = id
        self.title = title
        self.executableName = executableName
        self.versionArguments = versionArguments
        self.minimumVersion = minimumVersion
        self.isRequired = isRequired
        self.missingRemedy = missingRemedy
        self.locator = locator
        self.runner = runner
        self.parseVersion = parseVersion
    }

    public func run() async -> CheckResult {
        guard let path = locator.locate(executableName) else {
            return CheckResult(
                status: isRequired ? .failed : .warning,
                summary: "not installed",
                detail: "`\(executableName)` was not found in \(locator.searchPaths.count) "
                    + "search locations.",
                remedy: missingRemedy
            )
        }

        let invocation = ProcessInvocation(executablePath: path, arguments: versionArguments)
        let result: ProcessResult
        do {
            result = try await runner.run(invocation)
        } catch {
            return CheckResult(
                status: .failed,
                summary: "could not be run",
                detail: "\(path) failed to launch: \(error)",
                remedy: missingRemedy
            )
        }

        guard result.isSuccess else {
            return CheckResult(
                status: .failed,
                summary: "installed but not working",
                detail: "`\(path) \(versionArguments.joined(separator: " "))` exited with "
                    + "\(result.exitCode).\n\(result.standardError.trimmed())",
                remedy: missingRemedy
            )
        }

        // The binary runs. An unreadable version string is not a reason to block the user —
        // report success and say the version is unknown.
        guard let version = parseVersion(result) else {
            return CheckResult(
                status: .ok,
                summary: "installed",
                detail: "Version could not be determined from: \(result.trimmedOutput)"
            )
        }

        if let minimum = minimumVersion, version < minimum {
            return CheckResult(
                status: .warning,
                summary: "\(executableName) \(version)",
                detail: "Version \(minimum) or newer is recommended.",
                remedy: missingRemedy
            )
        }

        return CheckResult(status: .ok, summary: "\(executableName) \(version)", detail: path)
    }
}

extension String {
    func trimmed() -> String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
