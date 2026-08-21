import Foundation
import GRDB

extension AppDatabase {
    /// Migrations are append-only and never edited once shipped. To change the schema, add a new
    /// version below; `v1` stays exactly as it is.
    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1", migrate: Self.migrateV1)
        migrator.registerMigration("v2", migrate: Self.migrateV2)
        migrator.registerMigration("v3", migrate: Self.migrateV3)
        return migrator
    }

    /// Projects gather boards and hold notes.
    ///
    /// A project owns its notes and merely *references* its boards — the same rule a board
    /// follows with tasks. So `note` cascades from `project`, while `project_board` cascades
    /// only the membership row and leaves the board itself standing.
    private static func migrateV3(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE project (
              id         TEXT PRIMARY KEY,
              title      TEXT NOT NULL,
              summary    TEXT,
              position   INTEGER NOT NULL,
              created_at DATETIME NOT NULL
            )
            """)

        // Many-to-many, like board_task: one board can be relevant to several projects, and
        // pinning it to one would force people to duplicate boards to model that.
        try db.execute(sql: """
            CREATE TABLE project_board (
              project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
              board_id   TEXT NOT NULL REFERENCES board(id) ON DELETE CASCADE,
              position   INTEGER,
              PRIMARY KEY (project_id, board_id)
            )
            """)

        // `parent_id` self-reference is what makes notes nestable. It cascades: deleting a note
        // takes its subtree, which is why the UI must say how many notes that is before asking.
        try db.execute(sql: """
            CREATE TABLE note (
              id         TEXT PRIMARY KEY,
              project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
              parent_id  TEXT REFERENCES note(id) ON DELETE CASCADE,
              title      TEXT NOT NULL,
              body       TEXT,
              position   INTEGER NOT NULL,
              created_at DATETIME NOT NULL,
              updated_at DATETIME NOT NULL
            )
            """)

        try db.execute(sql: "CREATE INDEX idx_project_board_project ON project_board(project_id, position)")
        try db.execute(sql: "CREATE INDEX idx_note_project ON note(project_id, parent_id, position)")
    }

    /// Columns move from a single global setting to a property of each board, so two boards can
    /// have different workflows. Null means "the defaults" — no backfill, and no frozen JSON
    /// literal in a migration that would then have to live forever.
    private static func migrateV2(_ db: Database) throws {
        try db.execute(sql: "ALTER TABLE board ADD COLUMN columns TEXT")
    }

    private static func migrateV1(_ db: Database) throws {
        // A connection is a Jira account on a site. Several boards share one, so credentials are
        // asked for once per connection and never per board.
        try db.execute(sql: """
            CREATE TABLE jira_connection (
              id              TEXT PRIMARY KEY,
              label           TEXT NOT NULL,
              site_url        TEXT NOT NULL,
              deployment      TEXT NOT NULL,
              account_email   TEXT NOT NULL,
              keychain_ref    TEXT NOT NULL,
              account_id      TEXT,
              display_name    TEXT,
              avatar_url      TEXT,
              status          TEXT NOT NULL,
              last_checked_at DATETIME,
              created_at      DATETIME NOT NULL,
              UNIQUE(site_url, account_email)
            )
            """)

        // A workspace is a repository — or just a folder, when use_worktree is 0.
        try db.execute(sql: """
            CREATE TABLE workspace (
              id              TEXT PRIMARY KEY,
              name            TEXT NOT NULL,
              repo_path       TEXT NOT NULL,
              is_git          INTEGER NOT NULL DEFAULT 1,
              use_worktree    INTEGER NOT NULL DEFAULT 1,
              default_branch  TEXT NOT NULL DEFAULT 'main',
              worktree_root   TEXT,
              branch_template TEXT DEFAULT 'feature/{key}',
              permission_mode TEXT,
              allowed_tools   TEXT,
              setup_command   TEXT,
              created_at      DATETIME NOT NULL
            )
            """)

        try db.execute(sql: """
            CREATE TABLE board (
              id                   TEXT PRIMARY KEY,
              title                TEXT NOT NULL,
              kind                 TEXT NOT NULL,
              connection_id        TEXT REFERENCES jira_connection(id) ON DELETE SET NULL,
              jql                  TEXT,
              source_hint          TEXT,
              default_workspace_id TEXT REFERENCES workspace(id) ON DELETE SET NULL,
              context_template     TEXT,
              sync_interval        INTEGER NOT NULL DEFAULT 300,
              last_synced_at       DATETIME,
              last_sync_error      TEXT,
              position             INTEGER NOT NULL,
              created_at           DATETIME NOT NULL
            )
            """)

        // One table for local and mirrored tasks; `source` decides whether it is read-only.
        // The unique key is connection + key, so PROJ-1 on two sites stays two tasks.
        try db.execute(sql: """
            CREATE TABLE task (
              id                   TEXT PRIMARY KEY,
              source               TEXT NOT NULL,
              connection_id        TEXT REFERENCES jira_connection(id) ON DELETE SET NULL,
              external_key         TEXT,
              external_url         TEXT,
              title                TEXT NOT NULL,
              description          TEXT,
              status               TEXT,
              assignee             TEXT,
              labels               TEXT,
              raw                  TEXT,
              workspace_id         TEXT REFERENCES workspace(id) ON DELETE SET NULL,
              working_dir_override TEXT,
              updated_at           DATETIME,
              synced_at            DATETIME,
              missing_since        DATETIME,
              created_at           DATETIME NOT NULL,
              UNIQUE(source, connection_id, external_key)
            )
            """)

        // Overlapping JQL means one task can sit on several boards.
        try db.execute(sql: """
            CREATE TABLE board_task (
              board_id TEXT NOT NULL REFERENCES board(id) ON DELETE CASCADE,
              task_id  TEXT NOT NULL REFERENCES task(id) ON DELETE CASCADE,
              position INTEGER,
              PRIMARY KEY (board_id, task_id)
            )
            """)

        // A session outlives its process: killing the process leaves a resumable session behind,
        // which is why deleting a task nulls the link rather than cascading.
        try db.execute(sql: """
            CREATE TABLE session (
              id                    TEXT PRIMARY KEY,
              agent_kind            TEXT NOT NULL DEFAULT 'claude_code',
              task_id               TEXT REFERENCES task(id) ON DELETE SET NULL,
              workspace_id          TEXT REFERENCES workspace(id) ON DELETE SET NULL,
              worktree_path         TEXT,
              branch                TEXT,
              title                 TEXT,
              state                 TEXT NOT NULL,
              host_kind             TEXT,
              host_ref              TEXT,
              pid                   INTEGER,
              pid_started_at        DATETIME,
              transcript_path       TEXT,
              transcript_offset     INTEGER NOT NULL DEFAULT 0,
              cost_usd              REAL NOT NULL DEFAULT 0,
              input_tokens          INTEGER NOT NULL DEFAULT 0,
              output_tokens         INTEGER NOT NULL DEFAULT 0,
              cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
              cache_read_tokens     INTEGER NOT NULL DEFAULT 0,
              last_message          TEXT,
              template_version      INTEGER,
              origin                TEXT NOT NULL,
              parent_session_id     TEXT REFERENCES session(id) ON DELETE SET NULL,
              last_activity_at      DATETIME,
              started_at            DATETIME NOT NULL,
              ended_at              DATETIME,
              exit_code             INTEGER
            )
            """)

        // Append-only. The single source of session history; nothing here is ever updated.
        try db.execute(sql: """
            CREATE TABLE session_event (
              id         INTEGER PRIMARY KEY AUTOINCREMENT,
              session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
              kind       TEXT NOT NULL,
              name       TEXT NOT NULL,
              payload    TEXT,
              created_at DATETIME NOT NULL
            )
            """)

        try db.execute(sql: """
            CREATE TABLE app_setting (
              key   TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
            """)

        try db.execute(sql: "CREATE INDEX idx_session_task ON session(task_id)")
        try db.execute(sql: "CREATE INDEX idx_session_state ON session(state)")
        try db.execute(sql: "CREATE INDEX idx_event_session ON session_event(session_id, id)")
        try db.execute(sql: "CREATE INDEX idx_board_task_board ON board_task(board_id, position)")
        try db.execute(sql: "CREATE INDEX idx_task_external ON task(connection_id, external_key)")
    }
}
