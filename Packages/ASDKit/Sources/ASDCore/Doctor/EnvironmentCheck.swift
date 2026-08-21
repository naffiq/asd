import Foundation

/// The outcome of one onboarding check.
public struct CheckResult: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// Nothing to do.
        case ok
        /// Usable, but something will bite later — an old version, a missing optional tool.
        case warning
        /// The app cannot do its job until this is fixed.
        case failed
    }

    public var status: Status
    /// One line, shown next to the check's title: `"claude 2.1.238"`, `"not installed"`.
    public var summary: String
    /// Optional longer explanation, shown when the row is expanded.
    public var detail: String?
    /// What the "Fix" button does. `nil` means there is nothing to offer.
    public var remedy: Remedy?

    public init(
        status: Status,
        summary: String,
        detail: String? = nil,
        remedy: Remedy? = nil
    ) {
        self.status = status
        self.summary = summary
        self.detail = detail
        self.remedy = remedy
    }

    public var isBlocking: Bool { status == .failed }
}

/// A concrete, one-click action that resolves a failed check.
///
/// Spec §10: every onboarding item carries a "Fix" button. A check that can only print an error
/// message is a check that will be ignored, so a remedy is expected wherever one is possible.
public struct Remedy: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Run a command and re-run the check. Used for `brew install tmux`.
        case run(ProcessInvocation)
        /// Open a URL — a docs page, or a login flow that has to happen in a browser.
        case openURL(URL)
        /// Nothing can be automated; show these instructions instead.
        case instructions(String)
    }

    /// Button label: `"Install tmux"`, `"Sign in"`.
    public var title: String
    public var action: Action

    public init(title: String, action: Action) {
        self.title = title
        self.action = action
    }
}

/// One row in the onboarding screen.
public protocol EnvironmentCheck: Sendable {
    /// Stable identifier, used to address a row from the UI and in tests.
    var id: String { get }
    /// Human-readable row title: `"Claude Code CLI"`.
    var title: String { get }
    func run() async -> CheckResult
}

/// Runs the onboarding checks and reports whether the app is ready to work.
public struct EnvironmentDoctor: Sendable {
    public let checks: [any EnvironmentCheck]

    public init(checks: [any EnvironmentCheck]) {
        self.checks = checks
    }

    /// Results in the same order as `checks`, so the UI list does not reshuffle between runs.
    public func runAll() async -> [Report.Entry] {
        await withTaskGroup(of: (Int, Report.Entry).self) { group in
            for (index, check) in checks.enumerated() {
                group.addTask {
                    (index, Report.Entry(id: check.id, title: check.title, result: await check.run()))
                }
            }
            var collected: [(Int, Report.Entry)] = []
            for await entry in group { collected.append(entry) }
            return Report(entries: collected.sorted { $0.0 < $1.0 }.map(\.1)).entries
        }
    }

    public func report() async -> Report {
        Report(entries: await runAll())
    }

    public struct Report: Sendable, Equatable {
        public struct Entry: Sendable, Equatable {
            public var id: String
            public var title: String
            public var result: CheckResult

            public init(id: String, title: String, result: CheckResult) {
                self.id = id
                self.title = title
                self.result = result
            }
        }

        public var entries: [Entry]

        public init(entries: [Entry]) {
            self.entries = entries
        }

        /// True when nothing is blocking. Warnings do not stop the app from being usable.
        public var isReady: Bool {
            !entries.contains { $0.result.isBlocking }
        }

        public var blocking: [Entry] {
            entries.filter(\.result.isBlocking)
        }

        public subscript(id: String) -> Entry? {
            entries.first { $0.id == id }
        }
    }
}
