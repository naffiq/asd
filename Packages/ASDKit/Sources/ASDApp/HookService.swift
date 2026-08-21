import ASDAgent
import ASDCore
import ASDData
import Foundation
import Observation

/// Brings the hook receiver up and keeps `~/.claude/settings.json` pointing at it.
///
/// Started once at launch. The port is different every time, so the settings entry is rewritten
/// on every start (spec §13.2) — which is safe to do because the merge only ever touches the
/// app's own entry.
@Observable
@MainActor
public final class HookService {
    public enum Status: Sendable, Equatable {
        case stopped
        case running(endpoint: URL)
        /// The receiver is up but the hooks could not be installed — most often because the
        /// settings file cannot be parsed (spec §13.4).
        case notInstalled(reason: String)

        public var isReceiving: Bool {
            if case .running = self { return true }
            return false
        }
    }

    public private(set) var status: Status = .stopped

    private let receiver: HookReceiver
    private let merger: HookSettingsMerger

    public init(sessions: SessionStore, merger: HookSettingsMerger = HookSettingsMerger()) {
        let router = HookRouter(sessions: sessions)
        self.merger = merger
        self.receiver = HookReceiver { event in
            await router.handle(event)
        }
    }

    public func start() async {
        do {
            let endpoint = try await receiver.start()
            let secret = await receiver.secret

            do {
                try merger.install(endpoint: endpoint, secret: secret)
                status = .running(endpoint: endpoint)
            } catch {
                // The receiver is fine; the app simply will not be told anything. Worth saying
                // out loud rather than looking like sessions that never change state.
                status = .notInstalled(
                    reason: (error as? LocalizedError)?.errorDescription
                        ?? String(describing: error)
                )
            }
        } catch {
            status = .notInstalled(reason: String(describing: error))
        }
    }

    /// Stops listening and takes the hooks back out.
    ///
    /// Leaving them installed would point every `claude` on the machine at a port nothing is
    /// listening on, for as long as the app stays closed.
    public func stop() async {
        try? merger.uninstall()
        await receiver.stop()
        status = .stopped
    }
}
