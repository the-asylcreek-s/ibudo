# Libghostty-vt 1 migration implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Adopt libghostty-vt 1.0 in the local server, expose useful terminal context, and validate its snapshot and input APIs for future clients.

**Architecture:** The Go server continues to own PTYs and canonical terminal state. Native GhosttyKit retains its current version and ANSI snapshot/output protocol. Binary snapshots and event encoding get a separate executable probe because the native surface cannot import a public terminal handle.

**Tech stack:** Go/cgo, libghostty-vt 1.0, Zig 0.17 for the headless library; existing Swift/GhosttyKit and Zig 0.15.2 for the renderer.

**Source spec:** [Release research](../spikes/2026-11-11-libghostty-vt-1-release-research.md).

## 1. Server dependency migration

- Modify `scripts/zig-toolchain.sh` and `scripts/build-terminal-server.sh`: pin the headless release and its compiler independently of GhosttyKit. Preserve reproducible fingerprints and bundle linkage.
- Modify `TerminalServer/ghostty.go` and `TerminalServer/Patches/ghostty-vt/`: adopt public constructors/setters, retain replay behavior, remove query/title patches only where released behavior passes the existing contract.
- Test existing Go snapshot, appearance, query, lifecycle, backpressure and multi-terminal suites before and after the migration with `just terminal-server-test`.
- Test partial parser continuation and upstream query defaults explicitly. Preserve one server reply per application query and silent title reports.
- Inspect bundle dylib install names and run `just terminal-server-verify-startup` with isolated test state. Do not restart installed apps or user shells.
- Replan if native replay cannot preserve existing tests. Do not replace the renderer to unblock this task.

## 2. Terminal context

- Modify `TerminalServer/main.go` protocol dispatch and add a focused context adapter/test file.
- Add an attached, read-only `context` request returning visible text and shell-reported title/PWD with the existing terminal identity and sequence. Document it in `TerminalServer/PROTOCOL.md`.
- Keep shell reports separate from OS process state. Copy borrowed data while holding the existing terminal mutex. Do not add unsolicited metadata to every output frame.
- Verify context through a socket-level test, including missing attachment and unsupported backends.

## 3. Snapshot and input probe

- Add a standalone C probe and runner under `TerminalServer/Experiments/`; exclude it from Go/Xcode production targets.
- Verify same-version binary round trips for both screens/history and unfinished UTF-8/escape sequences, including incremental restore. Record format/version limits and the absent native import path.
- Verify keyboard mode changes and bracketed paste against a real headless terminal. Keep production raw-input behavior intact until a client sends structured events.
- Update the research note with measured results and limitations. Do not introduce durable snapshot storage or a new production snapshot wire format.

## 4. Acceptance and review

- Run `just terminal-server-test`, `just terminal-server-lint`, build freshness, isolated startup verification, and the probe.
- Run `git diff --check` and inspect packaging. Build IbudoDebug if embedding changes are required; use shared DerivedData and existing recipes. If Swift changes, run repository-wide `swiftlint lint --no-cache --only-rule file_length` and the applicable focused tests.
- Sol reviews the implementation and evidence. Fix substantive findings and use a fresh Sol review for any re-check.
- No commits, pushes, installs, user-server restarts, workspace migration, or new remote transport in this task.
