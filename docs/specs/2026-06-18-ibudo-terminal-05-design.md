# Ibudo Terminal 05 Design

Date: 2026-06-18

Task: `terminal.05: Terminal Metadata Signals`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining choices are technical and are constrained by existing docs, current code, and local references: `terminal.05` should finish terminal metadata propagation without reopening terminal lifecycle, config reload, key routing, downstream panels, restore, SSH, or command intelligence.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `terminal.05` purpose, dependencies, exit criteria, unblocked tasks, and neighboring terminal task scope.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `terminal.02`, `terminal.03`, `terminal.04`, and `activity-diagnostics.02` evidence.
- `docs/specs/2026-06-13-ibudo-terminal-02-design.md` and completion evidence for pane-owned terminal lifecycle, requested/effective cwd, process exit routing, and exclusions.
- `docs/specs/2026-06-16-ibudo-terminal-03-design.md` and completion evidence for config reload, Ghostty shell integration config, diagnostics, and runtime-handle preservation.
- `docs/specs/2026-06-18-ibudo-terminal-04-completion.md` for terminal key, clipboard, and host shortcut ownership.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-design.md` and completion evidence for bounded runtime traces, redaction, and Activity Event correlation.
- `docs/architecture-decisions/06-terminal-shell-integration.md`, `13-activity-log-and-diagnostics-architecture.md`, `18-pane-identity-titles-indexes-and-terminal-metadata.md`, and `23-testing-strategy.md`.
- Current code in `IbudoCore`, `IbudoPaneRuntime`, `IbudoTerminalRuntime`, `IbudoDiagnostics`, `IbudoStorage`, and `Ibudo`.
- Local references in `Documents/{macterm,ghostty,cmux,muxy,warp,zed,t3code}` for Ghostty event routing, OSC 7 cwd semantics, title noise, notification gating, shell integration boundaries, and redaction.

## Decision

Implement `terminal.05` as a typed terminal metadata pipeline:

```text
libghostty callback
  -> IbudoTerminalRuntime typed signal
  -> TerminalRuntimeRegistry liveness/stale guard
  -> Ibudo metadata coordinator
  -> WorkspaceTabStore pane context and diagnostics
```

The selected model keeps Ghostty-specific parsing and callback types inside `IbudoTerminalRuntime`. App state consumes small Ibudo-owned value types for cwd, title, process exit, progress, notification, and shell integration status. Focus remains existing pane focus state routed through `pane.focus`.

`terminal.05` must complete these visible contracts:

- `requested_cwd`, `reported_cwd`, and `effective_cwd` are inspectable in terminal diagnostics.
- Accepted cwd reports update terminal pane context and future terminal inheritance.
- Accepted title reports update pane effective title after debounce unless the pane has a user title override.
- Ghostty/native focus reports continue to route through `pane.focus` and update `focusedPaneContentID` plus `lastFocusedTerminalLikePaneContentID`.
- Process exit continues through `TerminalExitRouter` and remains policy-owned by `terminal.02`.
- Progress signals are captured as low-volume metadata and runtime traces only in `terminal.05`; desktop notification, shell-integration unavailable, and process-exit outcomes may record Activity Events where the existing diagnostics policy allows it.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Typed metadata projection through existing runtime/store seams | Selected | Reuses `TerminalRuntimeRegistry`, `WorkspaceTabStore`, `TerminalExitRouter`, Activity Events, and runtime traces without duplicating lifecycle ownership. |
| Foreground-process-derived title intelligence | Deferred | Useful in `macterm`, but not required by the catalog exit criteria. It adds process-table polling and provenance complexity before Ibudo has proven OSC title noise is a product blocker. |
| Build downstream Files/Git/Ports/Restore behavior now | Rejected | Those tasks are explicitly unblocked by `terminal.05`; implementing them here would expand scope and hide metadata contract failures behind consumer behavior. |

## Scope

Included:

- Add terminal metadata value contracts for cwd, title, progress, desktop notification, command-finished diagnostics, shell integration status, and process-exit source metadata where current contracts are incomplete. Do not add focus to `TerminalMetadataSignal`.
- Reuse existing `requestedCWD`, `reportedCWD`, and `effectiveCWD` fields on `TerminalPaneContext`.
- Add app-level title metadata so pane effective titles can follow accepted program title reports while preserving user overrides.
- Add app-side cwd acceptance policy for reported local cwd values before updating `reportedCWD`.
- Add title debounce/coalescing with deterministic tests.
- Extend terminal debug snapshots and runtime trace attributes to expose requested, reported, and effective cwd, title source, user-title override state, shell integration status, progress state, and notification counters without terminal output or raw environment dumps.
- Route Ghostty title, progress, desktop notification, command-finished, and cwd callbacks through typed adapter signals.
- Keep focus updates on the existing `pane.focus` dispatch path.
- Keep process exit on the existing `TerminalExitRouter` path, while expanding diagnostics around source/status/duration.

Excluded:

- File tree follow behavior, Git repo resolution, ports scanning, restore implementation, and SSH terminal metadata.
- Config watchers or hot reload daemon.
- Terminal key, copy, paste, search, or shortcut changes.
- Shell prompt parsing, command history capture, command identity, command-block UI, or automatic command detection.
- Foreground-process polling for title provenance.
- Persistent terminal scrollback, process restore, command replay, or one-shot command panes.
- A diagnostics panel, export archive, macOS notification center integration, or new normal UI surface.
- Adding `IBUDO_WORKSPACE_ID` or `IBUDO_SOCKET_PATH` before user-managed workspace identity and a control socket exist.

## Metadata Model

Extend terminal-facing contracts around this shape:

```text
TerminalPaneContext
  requested_cwd
  reported_cwd
  effective_cwd = reported_cwd ?? requested_cwd
  title_metadata
  shell_integration_status
  environment_overrides
  terminal_profile_id
  startup_intent

TerminalTitleMetadata
  program_title
  last_reported_title
  title_source = user_override | program | fallback
  last_accepted_at

TerminalProgressMetadata
  state = none | set | indeterminate | paused | error
  percent
  updated_at

TerminalNotificationMetadata
  last_title
  last_body_summary
  unread_count
  updated_at
```

`PaneContentRecord.effectiveTitle` should resolve:

```text
title_override ?? terminal_context.title_metadata.program_title ?? fallback_title
```

Workspace tab display title should continue to preserve `userTitleOverride`. The visible workspace tab label no longer follows terminal title metadata; the 2026-06-24 workspace tab title policy supersedes the earlier projection rule. Terminal title metadata remains pane metadata and is not persisted as a stable workspace tab name.

## Signal Policies

### Cwd

`requested_cwd` remains the launch cwd selected by `terminal.02`. `reported_cwd` is the latest accepted local cwd reported by Ghostty/libghostty. `effective_cwd` remains `reported_cwd ?? requested_cwd`.

Accepted reported cwd values must be:

- non-empty after trimming
- local paths, not remote URI strings
- absolute paths
- directories at the time of acceptance

Invalid cwd reports are ignored and traced as `terminal.metadata.cwd_ignored`. They must not clear the last accepted `reported_cwd` and must not poison future pane inheritance.

Ghostty/libghostty remains the first source. Ibudo shell hooks stay deferred until a missing signal is proven in runtime evidence.

### Title

Ghostty title callbacks are accepted as weak program-title signals, not process identity.

Title updates are debounced for 30 ms per pane with an injectable scheduler or clock for tests. The latest pending value wins.

Ignored title values:

- empty or whitespace-only
- equal to the current effective cwd, reported cwd, requested cwd, or their home-relative forms
- unchanged from the current accepted program title

Accepted program titles are capped at 160 characters for pane state and then passed through the existing redaction/truncation policy before traces or Activity Events. Ignored title updates are debug-traced only. Accepted title updates are low-volume traces and update pane title metadata. They do not override `titleOverride`.

Foreground-process-derived titles are intentionally deferred. If implementation evidence shows OSC title noise still breaks normal use after the policy above, that should become a focused follow-up instead of expanding `terminal.05`.

### Focus

Focus stays owned by pane focus state.

The Ghostty focus callback already reaches `TerminalRuntimeRegistry`. `terminal.05` should keep the existing dispatch route:

```text
observed terminal focus -> pane.focus action -> WorkspaceTabStore.focusPaneContent
```

This keeps command routing, menu availability, action context projection, `focusedPaneContentID`, and `lastFocusedTerminalLikePaneContentID` consistent.

Programmatic app focus must not echo into duplicate focus dispatch. Existing `isApplyingProgrammaticFocus` behavior should remain covered.

### Process Exit

`TerminalExitRouter` remains the only app policy owner for process exit.

`terminal.05` should not rewrite close/replacement behavior. It should add regression coverage and richer diagnostics so process exit records include:

- pane id
- workspace tab id
- requested cwd
- reported cwd when available
- effective cwd
- exit kind
- exit code or signal when available
- runtime duration when available
- exit status source

### Progress And Command Finished

Progress reports are transient pane metadata and runtime trace facts. They should not create normal UI or high-volume Activity Events in this task.

Command-finished callbacks are diagnostics only, except where they are already part of the process-exit bridge. Do not infer command identity, command text, or shell history.

Trace only:

```text
terminal.metadata.progress
terminal.metadata.command_finished
```

The trace payload may include state, percent, exit code, and duration. It must not include command text or terminal output.

### Notifications

Desktop notification callbacks should produce Activity Events with pane context. The originating pane's app-visible focus state controls attention; a pane focused inside an inactive workspace tab is not app-visible focused.

| Origin state | Activity Event | Attention |
| --- | --- | --- |
| Origin pane focused in the selected workspace tab | recorded | none |
| Origin pane not focused, or focused only in an inactive workspace tab | recorded | unread |

This task does not add macOS Notification Center integration. Notification title/body must be redacted and truncated before Activity Event persistence or runtime traces.

### Shell Integration Status

Diagnostics should report whether Ghostty shell integration was requested, injected, unavailable, or disabled by config. The status is a diagnostic fact, not a settings UI.

Do not add more shell hooks unless runtime evidence proves Ghostty/libghostty cannot provide a required signal.

## Components

| Component | Responsibility |
| --- | --- |
| `TerminalMetadataSignal` | Ibudo-owned enum for title, cwd, progress, notification, command-finished, and shell integration status. Focus remains on the existing pane focus route, not a metadata signal. |
| `TerminalMetadataSnapshot` | Persistent/transient terminal metadata value with requested/reported/effective cwd, title metadata, progress, notification summary, and shell integration status. Runtime debug snapshots must derive live focus from registry/app focus state outside the metadata snapshot; runtime state and process-exit source remain on `TerminalRuntimeDebugSnapshot`. |
| `TerminalMetadataPolicy` | Pure policy for cwd acceptance, title trimming/noise rejection, progress normalization, and notification redaction inputs. |
| `TerminalMetadataCoordinator` | App-level main-actor bridge that receives live signals, applies policies, updates `WorkspaceTabStore`, records traces, and appends low-volume Activity Events only for eligible signals such as desktop notifications and shell-integration unavailable. |
| `TerminalRuntimeRegistry` integration | Guards signals by live `PaneContentID`, drops stale callbacks, and exposes debug snapshots. |
| `GhosttyTerminalRuntimeAdapter` integration | Converts Ghostty delegates into Ibudo metadata signals without exposing Ghostty types to app modules. |
| Fake/headless adapters | Emit deterministic metadata signals for pure tests without real Ghostty surfaces. |

## Route Through Completed Work

`terminal.05` should reuse completed foundations:

- Use `TerminalRuntimeRegistry` keyed by `PaneContentID`; do not introduce another terminal runtime owner.
- Use existing `TerminalPaneContext.requestedCWD`, `reportedCWD`, and `effectiveCWD`.
- Use `WorkspaceTabStore.recordTerminalReportedCWD` or a policy-backed replacement with the same store ownership.
- Use the existing observed-focus dispatch route through `pane.focus`.
- Preserve `TerminalExitRouter` and `terminal.when_last_pane_exits` behavior from `terminal.02`.
- Preserve config reload behavior from `terminal.03`; metadata updates must not recreate handles or reload config.
- Preserve terminal key/clipboard behavior from `terminal.04`.
- Record runtime traces through `IbudoDiagnostics`.
- Record user/debug-visible notification and process-exit events through `ActivityEventStore`.

## Diagnostics And Activity

Runtime traces should include metadata spans only at state boundaries:

```text
terminal.metadata.cwd_changed
terminal.metadata.cwd_ignored
terminal.metadata.title_changed
terminal.metadata.title_ignored
terminal.metadata.stale
terminal.metadata.progress
terminal.metadata.notification
terminal.metadata.command_finished
terminal.metadata.shell_integration
terminal.lifecycle.process_exit
```

Observed focus should continue through the existing `pane.focus` path. It may appear in existing pane focus diagnostics, but `terminal.05` must not introduce a second focus signal route.

Trace attributes may include pane id, workspace tab id, requested cwd, reported cwd, effective cwd, title source, derived focus state, shell integration status, progress state, percent, exit status, duration, and diagnostic code.

Trace attributes must not include terminal byte streams, full terminal output, raw command text, raw environment dumps, auth material, or unbounded notification body text.

Activity Events should remain low-volume:

- Process exit policy outcomes already recorded by `TerminalExitRouter`.
- Desktop notifications are recorded with redacted/truncated title/body.
- Shell integration unavailable is recorded once per affected pane launch or meaningful transition.
- Ignored cwd/title reports are traces only unless they indicate shell integration unavailable.

## Downstream Contract

`terminal.05` should leave later tasks with stable inputs:

- `storage-restore.03` can persist/restore fresh terminals from `effective_cwd`.
- `git-changes.02` can resolve a local repo from focused local terminal `effective_cwd`.
- `file-preview.03` and `file-preview.04` can follow the last focused terminal-like cwd without retargeting captured panes.
- `ports.01` can use local machine scope while associating events with the focused terminal pane.
- SSH tasks can add remote cwd without treating remote cwd as a local filesystem path.

Do not implement those consumers in `terminal.05`.

## Testing And Evidence

Pure SwiftPM tests should cover:

- cwd policy accepts valid absolute local directories and ignores empty, relative, remote, or missing paths
- accepted reported cwd updates `effectiveCWD`
- invalid reported cwd does not clear the previous accepted reported cwd
- new panes and new tabs inherit accepted `effectiveCWD`
- title policy trims, debounces, coalesces, ignores empty/noisy/path titles, and preserves user title overrides
- pane effective title precedence is user override, program title, fallback
- observed focus updates focused pane and last focused terminal-like pane through the existing focus reducer path
- stale metadata callbacks for destroyed/missing panes are ignored and traced
- progress and command-finished traces exclude command text and terminal output
- notification Activity Events are redacted/truncated and use pane context
- terminal debug snapshots include requested, reported, and effective cwd

Focused component tests should cover:

- `TerminalRuntimeBootstrap` binds metadata handlers at launch
- `TerminalRuntimeRegistry` drops stale metadata callbacks and records trace attributes
- `RuntimeLaunchBootstrap` wires metadata updates into `WorkspaceTabStore`
- `WorkspaceTabActionContextProjection` exposes effective cwd after reported cwd changes
- `WorkspaceTabActionContextProjection` refreshes pane title metadata after debounced terminal title metadata without replacing visible workspace tab labels
- `TerminalExitRouter` still closes/replaces panes according to policy after metadata changes
- config reload does not reset cwd/title/progress metadata or recreate handles; focus is covered separately through the existing `pane.focus` route

User-owned runtime acceptance should cover:

- a real Ghostty terminal reports cwd after shell integration emits OSC 7
- a program-set title updates pane title after debounce and empty/path-like title churn is ignored
- focusing the terminal surface updates app focus and last terminal-like context
- shell exit still follows configured last-pane policy
- notification callbacks are inspectable in traces or Activity Events without raw terminal output, and progress callbacks are inspectable in traces without raw terminal output

This real Ghostty/runtime checklist is user-confirmed evidence. The implementing agent must not claim or document these checks as complete unless the user confirms them.

Verification should use repo recipes and stable build state:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests
```

All Xcode checks must keep `-enableCodeCoverage NO`, `-parallel-testing-enabled NO`, and the shared DerivedData path from `justfile`.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| `requested_cwd`, `reported_cwd`, and `effective_cwd` are visible in diagnostics. | `TerminalMetadataSnapshot`, runtime trace attributes, and debug/test surfaces expose all three without terminal output or raw env dumps. |
| Title updates are debounced and ignored when empty/noisy. | `TerminalMetadataPolicy` applies trimming, path/noise rejection, unchanged-value filtering, and a 30 ms per-pane debounce. |
| Focus updates affect focused pane and last focused terminal-like pane correctly. | Ghostty focus continues through the `pane.focus` dispatch path and `WorkspaceTabStore.focusPaneContent`. |
| Process exit closes pane according to policy. | `TerminalExitRouter` remains the process-exit owner; `terminal.05` adds diagnostics and regression coverage without changing policy. |

## Completion Evidence

Completion evidence is recorded in `docs/specs/2026-06-18-ibudo-terminal-05-completion.md`.
