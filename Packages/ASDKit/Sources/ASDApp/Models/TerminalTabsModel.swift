import ASDCore
import ASDData
import Foundation
import Observation

/// Which sessions currently have a terminal open.
///
/// Only ever a view onto sessions: closing a tab here does nothing to the agent. Spec §7 makes
/// that separation the whole point — the process outlives the tab, and M4 adds the dialog that
/// says so when a tab is closed.
@Observable
@MainActor
public final class TerminalTabsModel {
    public private(set) var tabs: [Session] = []
    public var activeSessionID: String?

    /// The tab whose close is waiting on an answer, if any.
    public private(set) var pendingClose: Session?
    public private(set) var pendingSuggestion: TabCloseAction = .background

    private let sessions: SessionStore
    private let settings: AppSettingsStore
    private let terminator: SessionTerminator
    private nonisolated let observation = ObservationHandle()

    public init(
        sessions: SessionStore,
        settings: AppSettingsStore,
        terminator: SessionTerminator
    ) {
        self.sessions = sessions
        self.settings = settings
        self.terminator = terminator
    }

    deinit {
        observation.cancel()
    }

    /// Keeps open tabs in step with the sessions they show, so a state change or a rename lands
    /// in the tab without it being reopened.
    public func start() {
        observation.start { [sessions] in
            Task {
                do {
                    for try await latest in sessions.observeAll() {
                        let byID = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
                        // A session that no longer exists loses its tab; there is nothing to show.
                        self.tabs = self.tabs.compactMap { byID[$0.id] }
                        if let active = self.activeSessionID, byID[active] == nil {
                            self.activeSessionID = self.tabs.last?.id
                        }
                    }
                } catch {
                    // Nothing to report here: the tab list simply stops updating, and the
                    // sessions themselves are shown elsewhere.
                }
            }
        }
    }

    public func stop() {
        observation.cancel()
    }

    public func open(_ session: Session) {
        if !tabs.contains(where: { $0.id == session.id }) {
            tabs.append(session)
        }
        activeSessionID = session.id
    }

    /// Starts closing a tab, asking first if the policy says to (spec §7).
    ///
    /// Returns true when the tab was closed outright; false means a dialog is now waiting.
    @discardableResult
    public func requestClose(sessionID: String) async -> Bool {
        guard let session = tab(id: sessionID) else { return true }

        let policy = (try? await settings.tabClosePolicy()) ?? .default
        let action = TabCloseDecision.action(
            for: policy,
            state: session.state,
            lastActivityAt: session.lastActivityAt
        )

        guard let action else {
            pendingSuggestion = TabCloseDecision.suggestion(
                state: session.state,
                lastActivityAt: session.lastActivityAt
            )
            pendingClose = session
            return false
        }

        await perform(action, on: session, remember: false)
        return true
    }

    /// Closes by the stored policy without asking — what ⌥⌘W does.
    public func closeByPolicy(sessionID: String) async {
        guard let session = tab(id: sessionID) else { return }
        let policy = (try? await settings.tabClosePolicy()) ?? .default
        let action = TabCloseDecision.action(
            for: policy,
            state: session.state,
            lastActivityAt: session.lastActivityAt
        )
            ?? TabCloseDecision.suggestion(
                state: session.state,
                lastActivityAt: session.lastActivityAt
            )
        await perform(action, on: session, remember: false)
    }

    /// The answer from the dialog.
    public func resolvePendingClose(_ action: TabCloseAction, remember: Bool) async {
        guard let session = pendingClose else { return }
        pendingClose = nil
        await perform(action, on: session, remember: remember)
    }

    private func perform(_ action: TabCloseAction, on session: Session, remember: Bool) async {
        if remember, action != .cancel {
            try? await settings.setTabClosePolicy(action == .kill ? .kill : .background)
        }

        switch action {
        case .cancel:
            return
        case .kill:
            // Stopping, not ending: the conversation stays and the session can be resumed.
            await terminator.stop(session)
            close(sessionID: session.id)
        case .background:
            close(sessionID: session.id)
        }
    }

    public func close(sessionID: String) {
        guard let index = tabs.firstIndex(where: { $0.id == sessionID }) else { return }
        tabs.remove(at: index)

        if activeSessionID == sessionID {
            // Select the neighbour rather than nothing, so closing a tab does not empty the view.
            activeSessionID = tabs[safe: index]?.id ?? tabs[safe: index - 1]?.id
        }
    }

    public func isOpen(sessionID: String) -> Bool {
        tabs.contains { $0.id == sessionID }
    }

    public func tab(id: String) -> Session? {
        tabs.first { $0.id == id }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
