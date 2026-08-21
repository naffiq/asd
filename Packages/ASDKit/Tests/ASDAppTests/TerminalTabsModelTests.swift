import ASDCore
import ASDData
import ASDHost
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// A host that records what it was asked to kill and reports nothing alive.
private final class QuietHost: SessionHost, @unchecked Sendable {
    let kind = "tmux"
    func isAvailable() async -> Bool { true }
    func spawn(_ request: SpawnRequest) async throws -> HostSession {
        HostSession(reference: request.reference)
    }
    func list() async throws -> [HostSession] { [] }
    func session(reference: String) async throws -> HostSession? { nil }
    func attachCommand(reference: String) -> ProcessInvocation {
        ProcessInvocation(executablePath: "/opt/homebrew/bin/tmux", arguments: [reference])
    }
    func kill(reference: String) async throws {}
    func capture(reference: String, lines: Int) async throws -> String { "" }
}

@MainActor
@Suite("Closing a terminal tab")
struct TerminalTabsModelTests {

    private struct Harness {
        let sessions: SessionStore
        let settings: AppSettingsStore
        let model: TerminalTabsModel

        @MainActor
        init() async throws {
            let database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            settings = AppSettingsStore(database: database)
            let host = QuietHost()
            model = TerminalTabsModel(
                sessions: sessions,
                settings: settings,
                terminator: SessionTerminator(sessions: sessions, host: host)
            )
        }

        @MainActor
        func openTab(state: SessionState = .running, activeSecondsAgo: TimeInterval? = 10) async throws -> Session {
            let session = try await sessions.create(
                Session(
                    state: state,
                    hostRef: "asd-x",
                    lastActivityAt: activeSecondsAgo.map { Date().addingTimeInterval(-$0) }
                )
            )
            model.open(session)
            return session
        }
    }

    // MARK: - Asking

    // Spec §7: the default is to ask, because leaving an agent running and stopping it are
    // genuinely different outcomes.
    @Test("by default closing a tab asks first")
    func asksByDefault() async throws {
        let h = try await Harness()
        let session = try await h.openTab()

        let closed = await h.model.requestClose(sessionID: session.id)

        #expect(!closed)
        #expect(h.model.pendingClose?.id == session.id)
        #expect(h.model.isOpen(sessionID: session.id), "the tab stays until the question is answered")
    }

    @Test("a busy agent is suggested to keep running")
    func suggestsBackgroundForBusyAgent() async throws {
        let h = try await Harness()
        let session = try await h.openTab(activeSecondsAgo: 5)

        _ = await h.model.requestClose(sessionID: session.id)

        #expect(h.model.pendingSuggestion == .background)
    }

    @Test("an idle agent is suggested to stop")
    func suggestsKillForIdleAgent() async throws {
        let h = try await Harness()
        let session = try await h.openTab(activeSecondsAgo: 600)

        _ = await h.model.requestClose(sessionID: session.id)

        #expect(h.model.pendingSuggestion == .kill)
    }

    // MARK: - Answering

    @Test("leaving it running closes the tab and touches nothing else")
    func backgroundClosesTabOnly() async throws {
        let h = try await Harness()
        let session = try await h.openTab()
        _ = await h.model.requestClose(sessionID: session.id)

        await h.model.resolvePendingClose(.background, remember: false)

        #expect(!h.model.isOpen(sessionID: session.id))
        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    // The reassurance the dialog promises has to be true: stopping leaves it resumable.
    @Test("stopping closes the tab and leaves the session resumable")
    func killStopsAndKeepsResumable() async throws {
        let h = try await Harness()
        let session = try await h.openTab()
        _ = await h.model.requestClose(sessionID: session.id)

        await h.model.resolvePendingClose(.kill, remember: false)

        #expect(!h.model.isOpen(sessionID: session.id))
        let reloaded = try await h.sessions.session(id: session.id)
        #expect(reloaded?.state == .resumable)
        #expect(reloaded?.endedAt == nil)
    }

    @Test("cancelling leaves the tab exactly as it was")
    func cancelKeepsEverything() async throws {
        let h = try await Harness()
        let session = try await h.openTab()
        _ = await h.model.requestClose(sessionID: session.id)

        await h.model.resolvePendingClose(.cancel, remember: false)

        #expect(h.model.isOpen(sessionID: session.id))
        #expect(h.model.pendingClose == nil)
        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    // MARK: - Remembering

    @Test("ticking the box makes the choice the new policy")
    func rememberingStoresThePolicy() async throws {
        let h = try await Harness()
        let session = try await h.openTab()
        _ = await h.model.requestClose(sessionID: session.id)

        await h.model.resolvePendingClose(.kill, remember: true)

        #expect(try await h.settings.tabClosePolicy() == .kill)
    }

    @Test("cancelling never becomes a policy")
    func cancelIsNeverRemembered() async throws {
        let h = try await Harness()
        let session = try await h.openTab()
        _ = await h.model.requestClose(sessionID: session.id)

        await h.model.resolvePendingClose(.cancel, remember: true)

        #expect(try await h.settings.tabClosePolicy() == .ask)
    }

    @Test("with a policy stored, closing does not ask again")
    func storedPolicySkipsTheDialog() async throws {
        let h = try await Harness()
        try await h.settings.setTabClosePolicy(.background)
        let session = try await h.openTab()

        let closed = await h.model.requestClose(sessionID: session.id)

        #expect(closed)
        #expect(h.model.pendingClose == nil)
        #expect(!h.model.isOpen(sessionID: session.id))
    }

    // MARK: - Closing by policy

    // ⌥⌘W: no dialog, whatever the policy says.
    @Test("closing by policy never asks, even when the policy is to ask")
    func closeByPolicyNeverAsks() async throws {
        let h = try await Harness()
        let session = try await h.openTab(activeSecondsAgo: 5)

        await h.model.closeByPolicy(sessionID: session.id)

        #expect(h.model.pendingClose == nil)
        #expect(!h.model.isOpen(sessionID: session.id))
        // The suggestion applies: a busy agent keeps running.
        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    @Test("closing by policy on an idle agent stops it")
    func closeByPolicyStopsIdleAgent() async throws {
        let h = try await Harness()
        let session = try await h.openTab(activeSecondsAgo: 600)

        await h.model.closeByPolicy(sessionID: session.id)

        #expect(try await h.sessions.session(id: session.id)?.state == .resumable)
    }

    @Test("closing a tab that is not open is harmless")
    func closingUnknownTab() async throws {
        let h = try await Harness()

        #expect(await h.model.requestClose(sessionID: "ghost"))
        await h.model.closeByPolicy(sessionID: "ghost")
    }
}
