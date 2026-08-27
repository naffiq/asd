import Foundation

/// Where a session is in its life (spec §7).
///
/// A session and a process are different things: killing the process does not destroy the
/// session, it makes it `resumable`. The UI has to make that obvious, or "Stop" feels far more
/// final than it is.
public enum SessionState: String, Sendable, Codable, CaseIterable {
    /// The process is starting. Nothing can be done with it yet.
    case starting
    /// The process is alive.
    case running
    /// A `Notification` hook says the agent is waiting for a person. Top priority in the UI.
    case waitingInput = "waiting_input"
    /// No process, but the transcript is on disk. Can be resumed.
    case resumable
    /// Finished deliberately. History only.
    case ended
    /// The process died. Can be resumed, and the error is worth showing.
    case failed

    /// States where a live process is expected to exist. What the reconciler checks against
    /// reality (spec §7).
    public static let live: Set<SessionState> = [.starting, .running, .waitingInput]

    public var expectsLiveProcess: Bool { Self.live.contains(self) }

    /// Whether `claude --resume` makes sense.
    public var isResumable: Bool {
        self == .resumable || self == .failed
    }

    /// Whether a terminal can be attached right now.
    public var isAttachable: Bool {
        self == .running || self == .waitingInput
    }

    public var isFinished: Bool {
        self == .ended
    }

    /// How loudly this state asks for a person, lowest first.
    ///
    /// Not the declaration order: `starting` is early in the lifecycle and near-last in urgency.
    /// Spec §7 puts `waitingInput` above everything because it is the one state where an agent
    /// is stalled until somebody acts; `ended` is last because it is the only one nothing can be
    /// done about.
    /// `failed` sits below the live states deliberately: a dead agent is not going anywhere, and
    /// a running one that is about to need something is the thing worth watching.
    public var urgency: Int {
        switch self {
        case .waitingInput: 0
        case .running: 1
        case .starting: 2
        case .failed: 3
        case .resumable: 4
        case .ended: 5
        }
    }

    /// The states in urgency order. Derived from `allCases` rather than written out a second
    /// time — a state left out of a hand-written list sorts alongside another one and quietly
    /// stops being findable.
    public static let byUrgency: [SessionState] = allCases.sorted { $0.urgency < $1.urgency }
}

/// Where a session came from (spec §6).
public enum SessionOrigin: String, Sendable, Codable, CaseIterable {
    /// Started from a task in this app.
    case tracker
    /// Started by the user in their own terminal and picked up from a hook. Never guessed at
    /// from transcript contents — only `cwd` matching a known worktree binds it to a task.
    case adopted
}
