import ASDCore
import ASDData
import ASDHost
import Foundation
import Observation

public struct ReconciliationReport: Sendable, Equatable {
    /// Sessions the app believed were running and that no longer have a process.
    public var markedResumable: [String]
    /// Live host sessions the app has no record of.
    public var unknownHostReferences: [String]
    /// Sessions left alone because they are too young for their host session to have appeared.
    public var withinGracePeriod: [String]
    /// Sessions stopped for having done nothing for hours.
    public var stoppedForIdleness: [String]

    public init(
        markedResumable: [String] = [],
        unknownHostReferences: [String] = [],
        withinGracePeriod: [String] = [],
        stoppedForIdleness: [String] = []
    ) {
        self.markedResumable = markedResumable
        self.unknownHostReferences = unknownHostReferences
        self.withinGracePeriod = withinGracePeriod
        self.stoppedForIdleness = stoppedForIdleness
    }

    public var changedAnything: Bool {
        !markedResumable.isEmpty || !stoppedForIdleness.isEmpty
    }
}

/// Checks what the app believes against what is actually running.
///
/// Invariant §2.3: the registry is always assumed stale. Processes are killed from outside, the
/// user exits the agent with Ctrl-C, the machine sleeps, tmux dies. Nothing else in the app
/// notices any of that — which is why a session shows as running long after it stopped.
///
/// A session that lost its process becomes `resumable`, never `ended`: the conversation is still
/// on disk and `claude --resume` brings it back (spec §7).
@Observable
@MainActor
public final class SessionReconciler {
    /// The last run's outcome, for a banner after a reboot.
    public private(set) var lastReport: ReconciliationReport?
    public private(set) var lastRunAt: Date?

    private let sessions: SessionStore
    private let host: any SessionHost
    private let now: @Sendable () -> Date
    /// A session that has just been created has not had time for its host session to appear.
    /// Reaping it would kill a launch that is still in progress.
    private let gracePeriod: TimeInterval
    /// Spec §7: an agent left running for hours with nothing happening is stopped, which leaves
    /// it resumable. Nil switches the sweep off.
    private let idleTimeout: TimeInterval?
    /// Stopping is the terminator's job — the reconciler only decides that it should happen.
    /// Marking a live session resumable without stopping its process would strand a tmux session
    /// nothing tracks any more.
    private let stopIdleSession: @MainActor (Session) async -> Void
    private nonisolated let ticker = ObservationHandle()

    public init(
        sessions: SessionStore,
        host: any SessionHost,
        now: @escaping @Sendable () -> Date = { Date() },
        gracePeriod: TimeInterval = 20,
        idleTimeout: TimeInterval? = 8 * 60 * 60,
        stopIdleSession: @escaping @MainActor (Session) async -> Void = { _ in }
    ) {
        self.sessions = sessions
        self.host = host
        self.now = now
        self.gracePeriod = gracePeriod
        self.idleTimeout = idleTimeout
        self.stopIdleSession = stopIdleSession
    }

    deinit {
        ticker.cancel()
    }

    // MARK: - Running

    /// Reconciles now, then every `interval` for as long as the app is open.
    public func start(interval: Duration = .seconds(15)) {
        ticker.start { [weak self] in
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.reconcile()
                    try? await Task.sleep(for: interval)
                }
            }
        }
    }

    public func stop() {
        ticker.cancel()
    }

    @discardableResult
    public func reconcile() async -> ReconciliationReport {
        var report = ReconciliationReport()

        let live: [HostSession]
        do {
            live = try await host.list()
        } catch {
            // The host itself being unreachable is not evidence that anything died. Declaring
            // every session dead because tmux hiccuped would be worse than saying nothing.
            return lastReport ?? report
        }

        let liveReferences = Set(live.map(\.reference))
        let believed: [Session]
        do {
            believed = try await sessions.sessionsExpectingLiveProcess()
        } catch {
            return lastReport ?? report
        }

        for session in believed {
            if let reference = session.hostRef, liveReferences.contains(reference) {
                continue
            }

            // A launch still in flight: the record exists, the tmux session does not yet.
            if now().timeIntervalSince(session.startedAt) < gracePeriod {
                report.withinGracePeriod.append(session.id)
                continue
            }

            try? await sessions.setState(
                .resumable,
                for: session.id,
                reason: Self.reason(for: session)
            )
            report.markedResumable.append(session.id)
        }

        report.stoppedForIdleness = await stopIdleSessions(among: believed, live: liveReferences)

        // Spec §7 step 4: a live session the app has no record of. Binding it to a task needs the
        // agent's own session id, which only a hook carries, so for now it is only reported.
        let knownReferences = Set(believed.compactMap(\.hostRef))
        report.unknownHostReferences = live
            .map(\.reference)
            .filter { $0.hasPrefix("asd-") && !knownReferences.contains($0) }

        lastReport = report
        lastRunAt = now()
        return report
    }

    /// Stops sessions that are alive but have done nothing for hours.
    ///
    /// Only ones still hosted: a session already reaped above has no process left to stop.
    private func stopIdleSessions(
        among believed: [Session],
        live liveReferences: Set<String>
    ) async -> [String] {
        guard let idleTimeout else { return [] }
        var stopped: [String] = []

        for session in believed {
            guard let reference = session.hostRef, liveReferences.contains(reference) else {
                continue
            }
            // Without hooks nothing updates `lastActivityAt`, so the session's own start is the
            // honest fallback for "nothing has happened since".
            let since = session.lastActivityAt ?? session.startedAt
            guard now().timeIntervalSince(since) >= idleTimeout else { continue }

            await stopIdleSession(session)
            try? await sessions.appendEvent(
                SessionEvent(
                    sessionId: session.id,
                    kind: .lifecycle,
                    name: "stopped after being idle",
                    payload: "idle for \(Int(idleTimeout / 3600))h"
                )
            )
            stopped.append(session.id)
        }
        return stopped
    }

    private static func reason(for session: Session) -> String {
        session.hostRef == nil
            ? "no host session was ever recorded"
            : "host session is gone"
    }
}
