# ASD Tracker — working agreements

A macOS task tracker where every task can be delegated to a local Claude Code agent. One user, one
machine, no server. Read `docs/spec.md` before changing anything structural; this file holds the
rules and the traps that are easy to fall into by accident.

`AGENTS.md` is a symlink to this file.

## Where the project is

| Milestone | State |
|---|---|
| **M0** skeleton, SQLite + migrations, onboarding checks | done |
| **M1** local boards, tasks, workspaces, working-directory resolution | done |
| **M2** `SessionHost` (tmux), `ClaudeCodeAdapter`, worktrees, terminal tab | done |
| **M3** HookReceiver, `session_event`, real session states | done |
| **M4** background sessions, kill ladder, All Sessions panel, Reconciler | done |
| **M5** Jira connections, mirror boards, read-only sync | done |
| **M6** PromptBuilder, cost, notifications, menu bar, transcript import | planned |
| **M7** GitLab (self-hosted) | after the prototype |

Projects sit alongside this list: schema `v3`, `ProjectStore`/`NoteStore`,
`ProjectScopeModel`/`ProjectModel`, and `App/Sources/Projects`. A project is the window's scope —
the switcher above the sidebar picks it, and the sidebar then shows that project's boards, its
nested notes and its terminals. There is **always** one: `ProjectScopeModel` creates
`My Project` when the database has none, and always ends up with a selection.

Work milestone by milestone; each one ends with a green suite, a build, and a manual check
agreed with the user before the next begins.

## The three invariants (spec §2)

1. **The UI never owns agent processes.** `SessionHost` always sits between SwiftUI and the PTY.
   The terminal view runs the *attach* command the host produced; it never starts an agent.
   Closing a tab detaches, it does not stop anything.
2. **Session state is never derived from the terminal screen.** No ANSI parsing, ever — not for
   status, not for cost. State comes from hooks (`HookRouter`) and the transcript (M6). The host
   reporting "this session exists" is evidence from the host, not from the screen, and is allowed.
3. **The process registry is always assumed stale** and is reconciled against reality.
   `SessionReconciler` runs on launch, every 15 seconds, on wake from sleep, and the moment a
   terminal's attach process ends. A session that lost its process becomes `resumable`, never
   `ended` — the conversation is still on disk.

## Layering

```
App/            SwiftUI views only. No logic, no construction. Owns SwiftTerm.
  └── ASDApp        wiring + view models + SessionLauncher; sees every other target
        ├── ASDData     GRDB: schema, migrations, records, stores
        ├── ASDAgent    everything that knows Claude Code's CLI
        ├── ASDHost     everything that knows tmux
        ├── ASDJira     everything that knows Jira's REST API
        └── ASDCore     value types and the seams
```

`ASDCore` depends on nothing. `ASDAgent` and `ASDHost` never depend on each other, and neither
depends on `ASDData`.

- **Claude Code flags live only in `ASDAgent/ClaudeCodeCLI.swift`** (spec §13.10). A `--flag`
  string anywhere else is a bug.
- **tmux arguments live only in `ASDHost/TmuxSessionHost.swift`.** Same rule.
- **Jira endpoints live only in `ASDJira`.** The sync engine sees `JiraAPI`, never a URL.
- **View models go in `ASDApp`**, not in `App/`, so behaviour is testable without launching the
  app. A view that contains a decision is a view model that has not been written yet.
- **SwiftTerm is declared in `project.yml`, not in `Package.swift`** — keeping AppKit out of the
  package is what keeps `swift test` under a second.

## The design system

`App/Sources/DesignSystem/` is the only place a size, a radius, a font or a colour is chosen. A
numeric literal in a `.padding()`, a `cornerRadius:` or a `.system(size:)` anywhere else in
`App/Sources` is a value that has escaped it. There were 73 of them before it existed, and 10 and
12 both meant "card inset" — the same intent written twice, drifting apart every time one screen
was touched and the other was not.

| File | What it owns |
|---|---|
| `Spacing.swift` | Seven steps, base 4. Off-scale values round **down**. |
| `Radius.swift` | `small` 6, `medium` 10, `large` 16, all `.continuous`. Three steps, no more. |
| `Typography.swift` | Roles, named for the job. `cardTitle`, never `.system(size: 13, weight: .semibold)`. |
| `Palette.swift` | Every colour, plus `statusFill` — **one** soft backing, not three opacities. |
| `Surface.swift` | `.surface(_:radius:)`, `softCallout`, `Hairline`. A view names the step it sits on. |
| `Chips.swift` | `StatusChip`, `MetaChip`, `CountBadge`, `Keycap`, `SectionHeader`. |
| `Controls.swift` | The four button styles, `StatTile`, `SettingRow`, `SegmentedTabs`, `ProportionBar`. |
| `Sheet.swift` | `SheetFrame` and friends. Every sheet: one column, one primary action, ⏎ confirms. |

Rules that are not obvious from the files:

- **One primary button per screen.** Tinted buttons belong to a status; everything else is soft.
  Two filled blue buttons means the screen has not decided what it is for.
- **The symbol carries the state; colour only reinforces it.** `running` and `waitingInput` are
  green and orange, and they are the two this app can least afford to blur.
- **Emphasis is a budget.** A card glows only when its session is live or stalled. A board where
  every card glows says nothing.
- **`SessionStateAppearance` is the single mapping** from a `SessionState` to a name, a symbol and
  a colour. No view picks a status colour directly, or the board and the panels drift into
  disagreeing about what a session is doing.
- **Urgency order lives in `ASDCore` (`SessionState.byUrgency`)**, derived from `allCases`. A
  state left out of a hand-written order sorts alongside another one and stops being findable.
- The window is pinned to `.dark`. The four-step surface stack does not survive being
  reinterpreted in light mode — two of its greys collapse and a card stops being visible against
  its column. A light palette is a design decision, not a mechanical inversion.

## Commands

```sh
swift test --package-path Packages/ASDKit          # everything, ~1s
swift test --package-path Packages/ASDKit --filter Worktree
./scripts/test.sh                                  # + xcodegen + app build
xcodegen generate                                  # after editing project.yml
```

`ASD.xcodeproj` is **generated and gitignored**. Edit `project.yml`.

The app build needs `-skipPackagePluginValidation -skipMacroValidation`: SwiftTerm ships a
build-tool plugin and a non-interactive build cannot answer its trust prompt. `scripts/test.sh`
already passes them.

## Testing

Write the test first. Every external boundary goes behind a protocol so it can be faked.

**Two tiers.**

- **Hermetic** — no disk, no network, no subprocesses. `FakeProcessRunner`, `StubFileSystem`,
  `AppDatabase.inMemory()` from `ASDTestSupport`.
- **Contract** (`.tags(.contract)`) — real `git`, `tmux`, `claude`, `/bin/sh`, and a real on-disk
  `DatabasePool`. Six suites today. These are what keep the fakes honest: everything else asserts
  on argv and output we *believe* is right, and only these prove the belief. **Add one whenever a
  fake encodes a new assumption about a real tool.** Every production bug found so far was found
  by this tier.

**The seams.** `ProcessRunning`, `FileSystemReading`/`FileProbing`, `ExecutableLocator`,
`SessionHost`, `AgentAdapter`. Extend an existing one rather than reaching for `FileManager` or
`Process` directly.

**Assert on argv.** The argv *is* the contract with `git`, `tmux` and `claude`. Golden-argv tests
are how it stays pinned.

**Do not test with wall-clock timing.** A threshold on elapsed time is a test that fails when the
machine is busy. Assert on structure instead — an actor that counts overlap, a polled condition.
Use the `waitFor { }` helper for anything an observation delivers.

**Wait on one combined condition, not several in sequence.** Waiting for the first half of an
expected state, then asserting the second, is satisfied by the intermediate state and passes or
fails at random.

## Traps already hit — do not re-learn these

**Read-modify-write against an observed copy loses data.** A view model's record is refreshed
asynchronously by its observation. Two quick edits each compute their new value from a stale copy
and the first is lost. Do the read-modify-write **inside the store's transaction**
(`BoardStore.addColumn`, `renameColumn`, `reorderColumns` are the pattern).

**Paths must be compared with symlinks resolved.** macOS makes `/tmp` and `/var` symlinks; git
and tmux print resolved paths while the app computes unresolved ones. Use
`FileSystemReading.resolvingSymlinks`.

**SQLite stores dates to millisecond precision.** A record never equals its own reloaded copy
unless timestamps are rounded on the way in. Records do this in their initialisers
(`Date.truncatedToStorablePrecision`, `.storableNow`). Never construct a record's date any other
way.

**GRDB re-emits identical values.** Any write to a tracked table wakes every observation on it.
Always `.removeDuplicates()` before `.values(in:)`.

**Binaries are resolved with `ExecutableLocator`, never assumed to be on `PATH`.** A
Finder-launched app inherits `/usr/bin:/bin:/usr/sbin:/sbin` and finds neither Homebrew nor
`~/.local/bin`. Shelling out to `which` inherits the same bare `PATH` and lies identically.

**`claude --help` does not list every flag it accepts.** `--append-system-prompt-file` works but
is absent from the options list. Detect such flags by probing (see
`ClaudeCodeCapabilities.probe`), not by reading help text.

**A missing CLI flag is a fallback, not a failure.** Spec §13.9: without `--session-id` the launch
still happens and the hook is matched by `TRACKER_SESSION_ID` in the environment. Only
`--resume` fails loudly, because silently starting a fresh session would lose the conversation.

**`tmux list-sessions` exits non-zero on a quiet machine.** "No server running" is an empty list,
not an error. Treating it as one makes the reconciler declare every session dead.

**SwiftUI: two `.alert` modifiers on one view do not both work.** One is presented and the other
silently ignored. Use a single enum-driven prompt.

**SwiftUI: an alert clears its `isPresented` binding before the action runs.** Reading the state
that the binding nils out gives `nil` and the button silently does nothing. Pass the value through
`.alert(..., presenting:)`.

**SwiftUI: `.inspector(isPresented: .constant(...))` loops.** The inspector writes back when
collapsed; a write that goes nowhere leaves SwiftUI reconciling forever. Use a real binding.

**SwiftUI: a double-click in a sidebar means "open".** Binding a rename to it puts a modal alert
in the way of opening the row, which reads as the app hanging. Renaming belongs in a context menu
or a settings screen.

**SwiftUI: `.frame(maxHeight: .infinity)` on scroll content makes it greedy** — it stretches to
the container and clips instead of scrolling.

**`NSLock.lock()` is unavailable from an async context.** A test double conforming to an async
protocol has to hand off to a synchronous helper — this bit twice while writing M4's fakes.

**A process needs time to install its signal handlers.** A contract test that signals immediately
after spawning kills a process meant to ignore that signal, which looks exactly like the kill
ladder failing to escalate. Wait for a readiness marker, never a fixed sleep.

**A UI that reports a fixed outcome for a variable situation lies.** The terminal's "process
ended" screen once said "the agent is still running in the background" whether the user had
detached or the agent had exited. Read the state; do not assume the common case.

**`/rest/api/3/search` is gone from Jira Cloud** (410). Its replacement `/search/jql` uses a
`nextPageToken` cursor, requires an explicit `fields` list, and no longer returns `total` — the
preview's count comes from `/search/approximate-count`. Server/DC still speaks v2 with `startAt`.

**An incremental JQL clause goes before `ORDER BY`, never appended.** `... ORDER BY created AND
updated >= ...` is rejected by Jira, and only on boards that happen to be sorted — so it looks
intermittent. `JQL.addingIncrementalClause` is the only way to build one.

**A mirrored issue can match several boards.** Look it up by `(connection_id, external_key)`
across the database, not within one board, or the second board's insert violates the unique
index. Overlapping JQL is a supported setup (spec §4).

**Not every `Notification` hook means the agent is waiting.** The CLI sends
`agent_completed` and `auth_success` through the same event, and treating those as
`waiting_input` is a standing false alarm on a finished session. Only the types in
`HookEvent.waitingNotificationTypes` count.

**Read-only means the *contents*, not the board.** A Jira mirror's tasks and columns are Jira's;
its name, default workspace, JQL and deletion are the user's. `BoardModel` splits this into
`canEditCards` / `canEditColumns` / `canEditSettings` — one flag for all three was wrong.

**A contract test that reads a live file sees what the running app did to it.** The settings
round-trip test has to clear the app's own entries first, or its baseline already contains what
the round trip is meant to add.

**A tree built from stored rows must never lose a row.** A note whose parent is missing, or one
caught in a parent cycle, has to surface at the root: a row that exists but is drawn nowhere
cannot be moved, renamed or deleted by the person who owns it. `Hierarchy.build` does this, and
`NoteStore.move` refuses the reparent that would cause it in the first place.

**A debounced write must let go of its own task handle before flushing.** The flush cancels the
pending task; when the pending task *is* the caller, it cancels itself and the GRDB write it is
awaiting fails with `CancellationError`. `ProjectModel.editBody` nils the handle first.

**A message posted to a screen that does not exist yet is lost.** The sidebar's "Delete…" on a
note navigates to that note and then asks — a `NotificationCenter` post raced the new screen's
subscription and silently did nothing every so often. The request lives on the model
(`notePendingDelete`) so the screen reads it whenever it appears.

**`hashValue` is seeded per process.** Anything derived from it — a colour picked out of a
palette, a bucket, an ordering — changes on every launch. `Accent.index` hashes with FNV-1a for
exactly this reason; a project that changes colour when the app restarts is not an identity.

**SwiftTerm exports its own `Color`.** Qualify `SwiftUI.Color` in any file that imports it.

**SwiftUI: `@FocusState` has to be bound to the `TextField` itself.** A `.focused($flag)` on a
wrapper view that *contains* the field binds to nothing — the flag never becomes true, so the
`onChange` that commits on blur never fires and the edit is silently lost. This is why
`BoardSettingsView`'s name field is spelled out rather than using `SheetTextField`.

**SwiftUI: arrow keys in a `TextField` move the caret, not your list.** A palette or a list driven
from a search field needs `.onKeyPress(.upArrow)` / `.downArrow` returning `.handled`, or the
selection never moves.

**A static `let` holding closures is not `Sendable` under Swift 6.** `PaletteRanking`'s section
order is an array of strings with the predicate on the enum, for exactly this reason.

**`Foundation.Process` deadlocks on output over a pipe buffer** (~64 KB) if you wait for exit
before draining. `SystemProcessRunner` drains both pipes concurrently; do not reimplement this.

**`deinit` is nonisolated and cannot touch `@MainActor` state.** Long-running observations go in
an `ObservationHandle` so they can be cancelled from `deinit`.

## Things that must not regress

- `~/.claude/settings.json` is merged into, never overwritten, and never touched when it fails to
  parse (spec §13.4). `HookSettingsMerger` is the only thing allowed to write it; its entries are
  found by their `__asd` marker, never by URL, because the port changes every launch (§13.2).
- The hook endpoint answers before it does anything with the event (§13.1). A slow response slows
  the *agent*, on every tool call, in every session on the machine.
- Hooks are uninstalled when the app quits, or every `claude` on the machine talks to a dead port.
- Never use `~` as an agent's working directory (spec §13.13). When the chain resolves nothing the
  answer is `.needsUserChoice`, never a guess.
- Never delete a worktree with uncommitted changes without explicit confirmation (spec §13.5).
  `WorktreeManager.remove` refuses without `force`.
- Stopping a session is not ending it. `SessionTerminator.stop` leaves it `resumable`; only the
  explicit "End Session" closes one. Every message about stopping has to say the conversation is
  kept, or people avoid the button.
- `kill -9` is the last rung of `KillLadder`, never the first move.
- There is always a project, and always a selected one. Nothing in the UI renders without one,
  so `ProjectScopeModel.settle` creates one rather than showing an empty state.
- Every board belongs to at least one project, or the sidebar can never show it again.
  `ProjectStore.adoptOrphanBoards` runs at launch and after a delete; `removeBoard` throws
  `wouldStrandBoard` on the last membership. Adoption is announced in the UI, never silent.
- Changing project must never hide a running terminal. `ProjectModel.splitTerminals` keeps the
  ones from elsewhere in their own section — a tab that disappears reads as an agent that died.
- A project gathers boards, never owns them. Deleting a project unlinks its boards and leaves
  them standing; it does own its notes, and those go with it. The prompt says both halves.
- Deleting a note takes its whole subtree. The prompt has to say how many notes that is — a leaf
  and a branch of twelve are very different deletions.
- A board is a view onto tasks, never their owner. Deleting a board must not delete a task;
  deleting a task must not delete its sessions — sessions are the valuable history.
- Every destructive action is preceded by a prompt that says what will and will not be lost.
- Tasks are per-connection unique by `(connection_id, external_key)`; `PROJ-1` on two Jira sites
  is two tasks (spec §13.12).
- An issue that drops out of a query gets `missing_since`; it is never deleted, because sessions
  hang off it (spec §9). Only a *full* sync sweeps — an incremental one never asked about the
  issues it did not fetch.
- The API token lives in the Keychain and nowhere else: not in the row, not in a URL, not in a
  log, not in `source_hint`.
- A connection-level failure (revoked token, unreachable site) is recorded on the connection, not
  repeated on every board that uses it.
- Migrations are append-only. `v1`, `v2` and `v3` are frozen; add `v4`.
- Mirrored boards are read-only end to end: edit affordances are **absent**, not disabled.

## Conventions

- English UI, strings extracted to `App/Resources/Localizable.xcstrings`. Code and tests in
  English.
- `TaskItem`, not `Task` — the domain type would collide with Swift Concurrency's everywhere.
- Comments explain *why*, especially where the obvious implementation is wrong. The traps above
  all have a comment at the site.
- Swift 6 language mode with complete concurrency. When it complains, it is usually right.

## What M3 will need

The hook receiver listens on `127.0.0.1:0`, so the port changes every launch and
`~/.claude/settings.json` must be updated at every startup (spec §13.2). Hooks are global: they
fire for **every** `claude` the user runs anywhere on the machine, including when the app is not
running. Keep the endpoint's response immediate and do the work on a queue (§13.1), and measure
the added latency before trusting it.

Useful facts already established about the hook payloads, which differ from the spec's
description: `Notification` carries `notification_type`
(`permission_prompt | agent_needs_input | idle_prompt | agent_completed | …`) — only some of those
mean `waiting_input`; `SessionEnd` carries `last_assistant_message`, which is the card's "last
message" without touching the transcript; `SessionStart` carries `reason`
(`startup | resume | clear | compact | fork`).
