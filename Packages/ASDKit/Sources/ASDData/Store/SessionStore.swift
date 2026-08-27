import ASDCore
import Foundation
import GRDB

public struct SessionStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Reads

    public func session(id: String) async throws -> Session? {
        try await database.reader.read { try Session.fetchOne($0, key: id) }
    }

    public func all() async throws -> [Session] {
        try await database.reader.read { try Self.ordered.fetchAll($0) }
    }

    public func sessions(forTask taskID: String) async throws -> [Session] {
        try await database.reader.read {
            try Self.ordered.filter(Session.CodingKeys.taskId == taskID).fetchAll($0)
        }
    }

    /// Sessions the app believes have a live process. What the reconciler checks (spec §7).
    public func sessionsExpectingLiveProcess() async throws -> [Session] {
        let states = SessionState.live.map(\.rawValue)
        return try await database.reader.read {
            try Self.ordered.filter(states.contains(Session.CodingKeys.state)).fetchAll($0)
        }
    }

    public func session(hostRef: String) async throws -> Session? {
        try await database.reader.read {
            try Session.filter(Session.CodingKeys.hostRef == hostRef).fetchOne($0)
        }
    }

    /// Every directory this task's sessions live in, for the "already running elsewhere" warning
    /// in the launch dialog (spec §5).
    public func worktreePaths(forTask taskID: String) async throws -> [String] {
        try await sessions(forTask: taskID).compactMap(\.worktreePath)
    }

    public func observeSessions(forTask taskID: String) -> AsyncValueObservation<[Session]> {
        ValueObservation
            .tracking {
                try Self.ordered.filter(Session.CodingKeys.taskId == taskID).fetchAll($0)
            }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func observeAll() -> AsyncValueObservation<[Session]> {
        ValueObservation
            .tracking { try Self.ordered.fetchAll($0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// How many sessions each board has in each state, for the badges in the sidebar.
    ///
    /// One grouped query rather than a fetch per board: the sidebar redraws on every session
    /// change, and a query per row turns a hook firing into a burst of reads.
    ///
    /// A session whose task sits on two boards is counted on both — a task genuinely is on both,
    /// and the badge answers "is anything on this board waiting for me".
    public func observeStatesByBoard() -> AsyncValueObservation<[String: [SessionState: Int]]> {
        ValueObservation
            .tracking { db in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT bt.board_id AS boardId, s.state AS state, COUNT(*) AS tally
                    FROM session s
                    JOIN board_task bt ON bt.task_id = s.task_id
                    GROUP BY bt.board_id, s.state
                    """)
                var counts: [String: [SessionState: Int]] = [:]
                for row in rows {
                    guard let board: String = row["boardId"],
                          let raw: String = row["state"],
                          let state = SessionState(rawValue: raw),
                          let tally: Int = row["tally"]
                    else { continue }
                    counts[board, default: [:]][state] = tally
                }
                return counts
            }
            // GRDB re-emits identical values on any write to a tracked table, and the sidebar
            // rebuilds every row when it does.
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// Newest first: the session someone wants is almost always the most recent one.
    private static var ordered: QueryInterfaceRequest<Session> {
        Session.order(Session.CodingKeys.startedAt.desc)
    }

    // MARK: - Writes

    @discardableResult
    public func create(_ session: Session) async throws -> Session {
        try await database.writer.write { db in
            try session.insert(db)
            try SessionEvent(
                sessionId: session.id,
                kind: .lifecycle,
                name: "created"
            ).insert(db)
        }
        return session
    }

    public func update(_ session: Session) async throws {
        try await database.writer.write { try session.update($0) }
    }

    /// Moves a session to a new state and records why, in one transaction.
    ///
    /// State and history always move together: a state change with no event in the log is a
    /// change nobody can explain afterwards, and the log is the only history there is (spec §4).
    public func setState(
        _ state: SessionState,
        for sessionID: String,
        reason: String,
        payload: String? = nil
    ) async throws {
        try await database.writer.write { db in
            guard var session = try Session.fetchOne(db, key: sessionID) else { return }
            guard session.state != state else { return }

            session.state = state
            if state.isFinished || state == .failed {
                session.endedAt = .storableNow
            }
            try session.update(db)

            try SessionEvent(
                sessionId: sessionID,
                kind: .lifecycle,
                name: reason,
                payload: payload
            ).insert(db)
        }
    }

    /// Records that the host started the session and where it lives.
    public func attachHost(
        sessionID: String,
        hostKind: String,
        hostRef: String,
        pid: Int?,
        pidStartedAt: Date?
    ) async throws {
        try await database.writer.write { db in
            guard var session = try Session.fetchOne(db, key: sessionID) else { return }
            session.hostKind = hostKind
            session.hostRef = hostRef
            session.pid = pid
            session.pidStartedAt = pidStartedAt?.truncatedToStorablePrecision
            try session.update(db)
        }
    }

    public func touch(sessionID: String, at date: Date = .storableNow) async throws {
        try await database.writer.write { db in
            guard var session = try Session.fetchOne(db, key: sessionID) else { return }
            session.lastActivityAt = date.truncatedToStorablePrecision
            try session.update(db)
        }
    }

    public func delete(id: String) async throws {
        try await database.writer.write { _ = try Session.deleteOne($0, key: id) }
    }

    // MARK: - Events

    @discardableResult
    public func appendEvent(_ event: SessionEvent) async throws -> SessionEvent {
        try await database.writer.write { db in
            var stored = event
            try stored.insert(db)
            return stored
        }
    }

    /// A session's history, oldest first — the order it happened in.
    public func events(forSession sessionID: String, limit: Int = 200) async throws -> [SessionEvent] {
        try await database.reader.read { db in
            try SessionEvent
                .filter(SessionEvent.CodingKeys.sessionId == sessionID)
                .order(SessionEvent.CodingKeys.id)
                .limit(limit)
                .fetchAll(db)
        }
    }
}
