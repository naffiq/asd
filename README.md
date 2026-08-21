# ASD Tracker

**A**gentic **S**oftware **D**evelopment tracker — a native macOS task tracker where every task
can be delegated to a local AI agent (Claude Code). Agent sessions live in a PTY inside the app
and stay bound to the task they were started from.

Single user, single machine. No server, no auth, no multitenancy.

## Layout

| Path | What |
|---|---|
| `Packages/ASDKit` | All logic. SwiftPM package — `swift test` here is the fast TDD loop. |
| `App` | SwiftUI shell. Views only; view models live in `ASDCore`. |
| `project.yml` | XcodeGen manifest. The `.xcodeproj` is generated, never committed. |
| `scripts/test.sh` | Full check: package tests + app build. |

## Getting started

```sh
brew install tmux xcodegen   # tmux is also offered by the app's onboarding
./scripts/test.sh            # package tests + app build
xcodegen generate && open ASD.xcodeproj
```

`swift test --package-path Packages/ASDKit` is the fast loop — the whole suite runs in about a
second, because everything above the seams is hermetic.

## Docs

- Specification: `docs/spec.md`
- Invariants, conventions and hard-won traps, for contributors human or agent:
  `CLAUDE.md` (also readable as `AGENTS.md`)
