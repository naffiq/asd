import Foundation

/// One hook delivery from Claude Code.
///
/// The envelope is the same for every event; the interesting differences are in the few extra
/// fields each one carries (verified against the current hooks reference, which differs from the
/// spec's description in ways that matter — see `notificationType` and `lastAssistantMessage`).
public struct HookEvent: Sendable, Equatable {
    /// The agent's own session id.
    public var sessionID: String
    public var name: String
    /// Where the conversation is on disk. The starting point for cost parsing in M6.
    public var transcriptPath: String?
    /// The directory the agent is working in. Spec §6: the only thing used to bind a session
    /// started elsewhere to a task.
    public var cwd: String?
    public var permissionMode: String?

    /// `Notification` only. Not every notification means the agent is waiting for a person, so
    /// this is what decides the state — the event name alone would be wrong.
    public var notificationType: String?
    /// `SessionEnd` only: the last thing the agent said, which is what a card shows without
    /// anyone attaching.
    public var lastAssistantMessage: String?
    /// `SessionStart` only: `startup | resume | clear | compact | fork`.
    public var reason: String?
    /// `PostToolUse` only.
    public var toolName: String?

    /// The whole payload, stored on the event row.
    public var raw: String?

    public init(
        sessionID: String,
        name: String,
        transcriptPath: String? = nil,
        cwd: String? = nil,
        permissionMode: String? = nil,
        notificationType: String? = nil,
        lastAssistantMessage: String? = nil,
        reason: String? = nil,
        toolName: String? = nil,
        raw: String? = nil
    ) {
        self.sessionID = sessionID
        self.name = name
        self.transcriptPath = transcriptPath
        self.cwd = cwd
        self.permissionMode = permissionMode
        self.notificationType = notificationType
        self.lastAssistantMessage = lastAssistantMessage
        self.reason = reason
        self.toolName = toolName
        self.raw = raw
    }

    public var event: HookEventName? { HookEventName(rawValue: name) }

    /// Which notification types mean a person has to do something.
    ///
    /// Spec §7 treats every `Notification` as "waiting for input", but the CLI sends several
    /// kinds — `agent_completed` and `auth_success` among them — and treating those as waiting
    /// would light up the menu bar for a session that has finished.
    public static let waitingNotificationTypes: Set<String> = [
        "permission_prompt", "agent_needs_input", "idle_prompt", "elicitation_dialog",
        "elicitation_url_dialog",
    ]

    public var meansWaitingForUser: Bool {
        guard event == .notification, let notificationType else { return false }
        return Self.waitingNotificationTypes.contains(notificationType)
    }

    // MARK: - Parsing

    public enum ParseFailure: Error, Equatable {
        case notAnObject
        case missingSessionID
        case missingEventName
    }

    public static func parse(_ data: Data) throws -> HookEvent {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseFailure.notAnObject
        }
        guard let sessionID = json["session_id"] as? String, !sessionID.isEmpty else {
            throw ParseFailure.missingSessionID
        }
        guard let name = json["hook_event_name"] as? String, !name.isEmpty else {
            throw ParseFailure.missingEventName
        }

        return HookEvent(
            sessionID: sessionID,
            name: name,
            transcriptPath: json["transcript_path"] as? String,
            cwd: json["cwd"] as? String,
            permissionMode: json["permission_mode"] as? String,
            notificationType: json["notification_type"] as? String,
            lastAssistantMessage: json["last_assistant_message"] as? String,
            reason: json["reason"] as? String,
            toolName: json["tool_name"] as? String,
            raw: String(decoding: data, as: UTF8.self)
        )
    }
}
