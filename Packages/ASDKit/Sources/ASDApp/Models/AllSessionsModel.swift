import ASDCore
import ASDData
import Foundation
import Observation

/// Every session across every task (spec §10).
///
/// Also where background sessions are managed, which is why the limit lives here: five agents
/// running unattended is a lot of tokens being spent out of sight.
@Observable
@MainActor
public final class AllSessionsModel {
    public enum Filter: String, Sendable, CaseIterable, Identifiable {
        case all
        case live
        case waitingInput
        case resumable
        case finished
        /// Started outside the app, or orphaned by a deleted task (spec §6).
        case unattached

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: "All"
            case .live: "Running"
            case .waitingInput: "Waiting"
            case .resumable: "Resumable"
            case .finished: "Finished"
            case .unattached: "Unattached"
            }
        }

        func matches(_ session: Session) -> Bool {
            switch self {
            case .all: true
            case .live: session.state.expectsLiveProcess
            case .waitingInput: session.state == .waitingInput
            case .resumable: session.state.isResumable
            case .finished: session.state.isFinished
            case .unattached: session.taskId == nil
            }
        }
    }

    public private(set) var sessions: [Session] = []
    /// Titles of the tasks the sessions belong to, so a row can name its task without a join.
    public private(set) var taskTitles: [String: String] = [:]
    public private(set) var hasLoaded = false
    public private(set) var lastError: String?
    public var filter: Filter = .all

    private let sessionsStore: SessionStore
    private let tasksStore: TaskStore
    private let terminator: SessionTerminator
    private let launcher: SessionLauncher
    private let backgroundLimit: Int
    private nonisolated let observation = ObservationHandle()

    public init(
        sessions: SessionStore,
        tasks: TaskStore,
        terminator: SessionTerminator,
        launcher: SessionLauncher,
        backgroundLimit: Int = 5
    ) {
        self.sessionsStore = sessions
        self.tasksStore = tasks
        self.terminator = terminator
        self.launcher = launcher
        self.backgroundLimit = backgroundLimit
    }

    deinit {
        observation.cancel()
    }

    public func start() {
        observation.start { [sessionsStore] in
            Task {
                do {
                    for try await sessions in sessionsStore.observeAll() {
                        self.sessions = sessions
                        self.hasLoaded = true
                        await self.refreshTaskTitles()
                    }
                } catch {
                    self.lastError = Self.message(for: error)
                }
            }
        }
    }

    public func stop() {
        observation.cancel()
    }

    // MARK: - Presentation

    public var filtered: [Session] {
        sessions.filter(filter.matches)
    }

    public func count(for filter: Filter) -> Int {
        sessions.filter(filter.matches).count
    }

    public func taskTitle(for session: Session) -> String? {
        session.taskId.flatMap { taskTitles[$0] }
    }

    /// One group per state that has anything in it, most urgent first.
    ///
    /// The screen is sorted by who needs you, not by when a session started: a list ordered by
    /// start time buries the one agent that is stalled under six that are fine. Within a group
    /// the most recently active comes first, because that is the one still moving.
    public var groups: [(state: SessionState, sessions: [Session])] {
        let byState = Dictionary(grouping: filtered, by: \.state)
        return SessionState.byUrgency.compactMap { state in
            guard let group = byState[state], !group.isEmpty else { return nil }
            return (state, group.sorted {
                ($0.lastActivityAt ?? $0.startedAt) > ($1.lastActivityAt ?? $1.startedAt)
            })
        }
    }

    /// How long agents have been working today.
    ///
    /// Real elapsed time from the session records, clipped to the day — a session that started
    /// last night contributes only the part of it that happened today, or the figure grows by
    /// eight hours the moment somebody leaves an agent running overnight.
    ///
    /// `now` and `calendar` are parameters so this can be asserted on without waiting for a
    /// clock; nothing in this app should have a test that depends on what time it is.
    public func agentTime(
        onDayOf now: Date = .now,
        calendar: Calendar = .current
    ) -> TimeInterval {
        let startOfDay = calendar.startOfDay(for: now)
        return sessions.reduce(into: 0) { total, session in
            let began = max(session.startedAt, startOfDay)
            let finished = min(session.endedAt ?? now, now)
            total += max(0, finished.timeIntervalSince(began))
        }
    }

    /// "2h 14m", or "14m" for anything under an hour. Never "0h 14m": the leading zero is a unit
    /// the reader has to discard.
    public func formattedAgentTime(
        onDayOf now: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        let seconds = Int(agentTime(onDayOf: now, calendar: calendar))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    /// Agents running with no terminal attached to them.
    public var backgroundCount: Int {
        sessions.filter { $0.state.expectsLiveProcess }.count
    }

    /// Spec §7: a configurable limit with a warning past it. Running agents cost money whether or
    /// not anyone is watching them.
    public var exceedsBackgroundLimit: Bool {
        backgroundCount > backgroundLimit
    }

    public var backgroundLimitDescription: String {
        "\(backgroundCount) agents are running (the limit is \(backgroundLimit))."
    }

    /// Sessions that did not survive a restart of the app or the machine (spec §7).
    ///
    /// Reported rather than acted on: resuming several agents at once is expensive, and doing it
    /// without being asked would be a surprise.
    public var didNotSurviveRestart: [Session] {
        sessions.filter { $0.state.isResumable && $0.hostRef != nil }
    }

    // MARK: - Actions

    public func stop(_ session: Session) async {
        await terminator.stop(session)
    }

    public func end(_ session: Session) async {
        await terminator.end(session)
    }

    @discardableResult
    public func resume(_ session: Session) async -> Session? {
        do {
            return try await launcher.resume(session)
        } catch {
            lastError = Self.message(for: error)
            return nil
        }
    }

    /// Deletes the record. The worktree is left alone — spec §13.5 forbids discarding work
    /// without asking, and this is not where that question is asked.
    public func delete(_ session: Session) async {
        do {
            try await sessionsStore.delete(id: session.id)
            lastError = nil
        } catch {
            lastError = Self.message(for: error)
        }
    }

    private func refreshTaskTitles() async {
        var titles: [String: String] = [:]
        for id in Set(sessions.compactMap(\.taskId)) {
            if let existing = taskTitles[id] {
                titles[id] = existing
                continue
            }
            titles[id] = try? await tasksStore.task(id: id)?.title
        }
        taskTitles = titles.compactMapValues { $0 }
    }

    /// A message worth showing. `String(describing:)` on an error prints its case name, which
    /// tells the user nothing.
    static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
