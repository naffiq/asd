import Foundation

/// What closing a terminal tab does. Stored in `app_setting` as `on_tab_close`.
public enum TabClosePolicy: String, Sendable, Codable, CaseIterable {
    /// Ask every time. The default: the two outcomes are not interchangeable.
    case ask
    /// Detach and leave the agent running.
    case background
    /// Stop the agent, which leaves the session resumable.
    case kill

    public static let `default` = TabClosePolicy.ask
}

public enum TabCloseAction: String, Sendable, Equatable {
    case background
    case kill
    /// Only ever the result of the user changing their mind in the dialog.
    case cancel
}

/// Decides what closing a tab should do, and which button the dialog should suggest.
///
/// Spec §7: a session and its process are different things, and killing one leaves the other
/// resumable. The dialog exists because neither answer is right for every case; the suggested
/// button exists because one of them usually is.
public enum TabCloseDecision {
    /// What to highlight when asking.
    ///
    /// An agent that has done something in the last couple of minutes is mid-task, and stopping
    /// it would throw away a turn in progress; one that has been idle is almost certainly
    /// finished with. Recency is the signal, not state alone.
    public static let recentActivityWindow: TimeInterval = 120

    public static func suggestion(
        state: SessionState,
        lastActivityAt: Date?,
        now: Date = Date()
    ) -> TabCloseAction {
        guard state.expectsLiveProcess else { return .kill }
        guard let lastActivityAt else {
            // Nothing has happened yet. A session that only just started is being set up, not
            // abandoned, so err towards keeping it.
            return state == .starting ? .background : .kill
        }
        return now.timeIntervalSince(lastActivityAt) <= recentActivityWindow ? .background : .kill
    }

    /// What closing should do given the stored policy. `nil` means the dialog has to be shown.
    public static func action(
        for policy: TabClosePolicy,
        state: SessionState,
        lastActivityAt: Date?,
        now: Date = Date()
    ) -> TabCloseAction? {
        switch policy {
        case .ask:
            return nil
        case .background:
            return .background
        case .kill:
            // A session with no process cannot be stopped; there is nothing to do but close.
            return state.expectsLiveProcess ? .kill : .background
        }
    }
}
