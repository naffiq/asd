import ASDCore
import Foundation
import GRDB

/// Typed keys for `app_setting`. Adding a setting means adding a case here, so the set of keys
/// stays greppable instead of being string literals scattered across the app.
public struct SettingKey: RawRepresentable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Last rung of the working-directory chain (spec §5).
    public static let defaultWorkspaceID = SettingKey(rawValue: "default_workspace_id")
    /// `ask | background | kill` — what closing a terminal tab does (spec §7).
    public static let onTabClose = SettingKey(rawValue: "on_tab_close")
    /// The project the whole window is scoped to. Absent means the unscoped view — every board,
    /// no notes.
    public static let selectedProjectID = SettingKey(rawValue: "selected_project_id")
    /// Whether the launch dialog's "start working immediately" box is ticked by default.
    public static let startWorkingImmediately = SettingKey(rawValue: "start_working_immediately")
}

public struct AppSettingsStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Raw values

    public func string(for key: SettingKey) async throws -> String? {
        try await database.reader.read { db in
            try String.fetchOne(
                db, sql: "SELECT value FROM app_setting WHERE key = ?", arguments: [key.rawValue]
            )
        }
    }

    /// Writing `nil` removes the row, so "unset" and "never set" behave identically.
    public func set(_ value: String?, for key: SettingKey) async throws {
        try await database.writer.write { db in
            guard let value else {
                try db.execute(
                    sql: "DELETE FROM app_setting WHERE key = ?", arguments: [key.rawValue]
                )
                return
            }
            try db.execute(
                sql: """
                    INSERT INTO app_setting (key, value) VALUES (?, ?)
                    ON CONFLICT(key) DO UPDATE SET value = excluded.value
                    """,
                arguments: [key.rawValue, value]
            )
        }
    }

    // MARK: - Codable values

    /// Returns `nil` when the value is missing *or* unreadable. A setting that fails to decode —
    /// written by an older build, or edited by hand — must fall back to the default rather than
    /// take the app down.
    public func value<T: Decodable>(_ type: T.Type, for key: SettingKey) async throws -> T? {
        guard let raw = try await string(for: key), let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func setValue<T: Encodable>(_ value: T?, for key: SettingKey) async throws {
        guard let value else {
            try await set(nil, for: key)
            return
        }
        let data = try JSONEncoder().encode(value)
        try await set(String(decoding: data, as: UTF8.self), for: key)
    }

    // MARK: - Typed accessors

    public func defaultWorkspaceID() async throws -> String? {
        try await string(for: .defaultWorkspaceID)
    }

    public func setDefaultWorkspaceID(_ id: String?) async throws {
        try await set(id, for: .defaultWorkspaceID)
    }

    public func selectedProjectID() async throws -> String? {
        try await string(for: .selectedProjectID)
    }

    public func setSelectedProjectID(_ id: String?) async throws {
        try await set(id, for: .selectedProjectID)
    }

    public func tabClosePolicy() async throws -> TabClosePolicy {
        TabClosePolicy(rawValue: try await string(for: .onTabClose) ?? "") ?? .default
    }

    public func setTabClosePolicy(_ policy: TabClosePolicy) async throws {
        try await set(policy.rawValue, for: .onTabClose)
    }

    /// Defaults to false: an agent that starts editing before the user has looked at the plan is
    /// a surprise, so opting in is deliberate and then remembered.
    public func startsWorkingImmediately() async throws -> Bool {
        try await string(for: .startWorkingImmediately) == "true"
    }

    public func setStartsWorkingImmediately(_ value: Bool) async throws {
        try await set(value ? "true" : "false", for: .startWorkingImmediately)
    }
}
