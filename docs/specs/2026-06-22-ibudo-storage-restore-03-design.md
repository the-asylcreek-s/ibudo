# Ibudo Storage Restore 03 Design

Date: 2026-06-22
Task: `storage-restore.03: Terminal And Pane Restore`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The docs define the task boundary tightly: `storage-restore.03` is the first task
that may apply the completed workspace-shaped restore plan to production startup.
It must restore pane layout and open terminal-like panes through the existing
workspace-shaped owner hierarchy, then launch restored terminal-like panes as fresh
sessions from saved effective cwd/context. It must not restore terminal or SSH
processes, scrollback, command history, command replay, startup commands, composer
drafts, workspace UI, or storage schema.

Automated verification is expected for this task. UI verification, visual
acceptance, and subjective interaction quality checks are the user's
responsibility only and must not be claimed by implementation evidence.

The original catalog entry predates `workspace.01`, `workspace.02`, and
`workspace.03`. This task now routes through the completed `WorkspaceStore`,
workspace actions/header switcher, and workspace-aware session plan instead of the
older flat `WorkspaceTabStore` restore shape.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `storage-restore.03`,
  `workspace.01`, `workspace.02`, `workspace.03`, `terminal.02`, `terminal.05`,
  `ssh.02`, and `ssh.03` scope.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed prerequisites and
  tasks that remain not started.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` for restore
  limitations, reset boundaries, recovery behavior, and downstream citation rules.
- `docs/specs/2026-06-19-ibudo-storage-restore-02-design.md` and completion
  evidence for session payloads, restore planning, reset, diagnostics, SQLite
  inspection, startup row preservation, and the explicit `.03` deferral.
- `docs/specs/2026-06-20-ibudo-workspace-01-design.md` and completion evidence for
  `WorkspaceStore`, `base`, per-workspace tab stores, selected-workspace routing,
  owner lookup, and workspace deletion lifecycle.
- `docs/specs/2026-06-21-ibudo-workspace-02-design.md` and completion evidence for
  `workspace.*` actions, action context, titlebar switcher, and preserved terminal
  close-confirmation behavior.
- `docs/specs/2026-06-21-ibudo-workspace-03-design.md` and completion evidence for
  `session_workspaces`, selected workspace persistence, workspace-shaped
  `SessionRestorePlan`, restored `WorkspaceStore` construction tests, and the
  continued production-launch restore deferral.
- `docs/specs/2026-06-13-ibudo-terminal-02-design.md` and completion evidence for
  pane-owned local terminal lifecycle, `TerminalRuntimeBootstrap`, fresh launch from
  requested cwd, close/exit policy, and runtime-handle ownership.
- `docs/specs/2026-06-18-ibudo-terminal-05-design.md` and completion evidence for
  accepted `reportedCWD`, `effectiveCWD`, title metadata, metadata diagnostics, and
  the downstream restore contract.
- `docs/architecture-decisions/03-persistence-and-restore-model.md`,
  `07-ssh-architecture.md`, `20-data-model-and-storage-architecture.md`, and
  `26-user-managed-workspaces.md`.
- Current source names for `SessionRestorePlan`, `SessionRestorePlanner`,
  `AppSessionRestoreBootstrap`, `RuntimeLaunchBootstrap`, `TerminalRuntimeBootstrap`,
  `SessionPersistenceCoordinator`, `SessionSnapshotProjection`, and
  `WorkspaceStore`.

## Decision

Implement `storage-restore.03` as production startup restore application over the
completed workspace-aware session plan:

```text
app startup
  -> storage bootstrap
  -> AppSessionRestoreBootstrap.plan(...)
  -> workspace-shaped SessionRestorePlan
  -> RuntimeLaunchBootstrap builds WorkspaceStore from the plan when restorable
  -> selected workspace and selected workspace tab are activated
  -> restored terminal-like panes launch fresh runtime handles from saved context
  -> startup preservation ends only after the restored runtime is installed safely
```

`RuntimeLaunchBootstrap` becomes the owner of applying the plan. The storage layer
continues to own row transport only; `SessionRestorePlanner` continues to validate,
prune, and recover rows; `WorkspaceStore` continues to own restored runtime state;
and the terminal/SSH runtime bootstrap paths continue to own fresh session launch.

Only valid persisted terminal-like pane rows classified in
`SessionRestorePlan.restoredTerminalPaneIDs` may launch during restore. Recovered
default terminal-like panes are fresh default state, not restored persisted panes.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Apply the workspace-shaped restore plan during production startup and launch restored terminal-like panes through existing terminal/SSH bootstrap seams | Selected | Satisfies the catalog after `workspace.03` and reuses completed storage, workspace, and terminal boundaries. |
| Rebuild restore from flat workspace-tab rows | Rejected | Ignores `workspace.03` and would lose selected workspace and per-workspace selected tab state. |
| Add new storage schema or rewrite payload models | Rejected | `workspace.03` completed the schema/payload layer; `.03` is application and launch behavior. |
| Restore process state, scrollback, previous commands, or startup commands | Rejected | Explicitly excluded by the storage contract and task exit criteria. |
| Exclude SSH restore because `ssh.02` is not complete in the tracker | Rejected | The catalog purpose includes SSH panes. The spec must either require bounded SSH restore for first-class SSH panes or mark completion blocked if the required SSH context/runtime does not exist. |

## Scope

Included:

- Apply `SessionRestorePlan.restored` and `SessionRestorePlan.recoveredDefault` to
  production runtime startup.
- Build runtime state from `SessionRestorePlan.workspaces` only as the owner hierarchy
  needed to restore pane layout and open terminal-like panes. Workspace identity,
  selection, tab ownership, focus, sidebar state, and display metadata are preserved
  insofar as the completed workspace-shaped plan already carries them, but they are not
  separate acceptance scope for workspace UX.
- Keep `SessionRestorePlan.disabled` and `emptyDefault` on the current fresh default
  launch path without deleting saved rows.
- Launch valid restored local terminal panes as fresh terminal runtime handles.
- Launch valid restored SSH terminal panes as fresh SSH sessions from saved SSH pane
  context when first-class SSH pane context and runtime support are present.
- Launch restored local terminals from the planner-hydrated `requestedCWD`, which is
  the saved `reportedCWD ?? requestedCWD` from the previous session.
- Validate launch cwd at runtime with the existing terminal cwd resolver; invalid,
  missing, unreadable, relative, or non-local cwd falls back to the default local cwd
  and records diagnostics.
- Activate the restored selected workspace and selected workspace tab through the
  existing workspace projection and titlebar/tab-strip refresh paths.
- Preserve startup row protection until restored runtime assembly is complete enough
  that initial layout, metadata, and projection callbacks cannot overwrite saved rows
  with a partial or fresh-default snapshot.
- After restore is safely installed, allow normal durable session writes for future
  user mutations and terminal metadata changes through `SessionPersistenceCoordinator`.
- Preserve existing workspace actions, titlebar switcher behavior, terminal close
  confirmation, terminal process-exit policy, config reload, and metadata handling.
- Extend traces and Activity Events only for restore application, launch fallback, and
  meaningful recovery/failure diagnostics.
- Add tests and automated non-visual evidence proving app restart restores layout and
  terminal-like panes as fresh sessions without restoring process state or scrollback.

Excluded:

- New SQLite tables, migrations, payload versions, or reset-table definitions.
- Changing `SessionRestorePlanner` recovery semantics except for bugs discovered while
  applying the already-defined plan.
- Restoring terminal process identity, PID, runtime handle identity, scrollback, command
  history, command replay, previous command text, progress state, notification unread
  state, or startup commands.
- Applying pane startup commands for restored panes.
- Persisting arbitrary terminal environment variables or expanding the environment
  allowlist.
- User-authored title storage outside the existing reset boundaries.
- Composer draft restore after normal app restart.
- Browser, file-preview, Changes, captured-panel, or diagnostics-panel restore.
- New SSH picker, host discovery, SSH config parsing, remote helper bootstrap, remote cwd
  tracking, remote file tree behavior, or remote capability features beyond the bounded
  fresh-session restore of already-defined first-class SSH pane context.
- Workspace schema, workspace actions, workspace switcher redesign, workspace shortcuts,
  native workspace menus, workspace command-palette dynamic rows, workspace reorder,
  last-tab-close policy, multi-window behavior, or durable workspaces outside resettable
  session state.
- Visible reset UI or diagnostics panel UI.

## Route Through Completed Work

- Use `AppSessionRestoreBootstrap.plan(...)` to read rows, build the restore plan,
  record restore traces, and append visible restore-warning Activity Events.
- Use the workspace-shaped `SessionRestorePlan` fields from `workspace.03`:
  `selectedWorkspaceID`, `workspaces`, and `restoredTerminalPaneIDs`.
- Use the restored `WorkspaceStore` construction path covered by `workspace.03`
  instead of rehydrating only the selected `WorkspaceTabStore`.
- Use `WorkspaceStore.selectedTabStore` for selected workspace action context and the
  titlebar tab strip after restore.
- Use owner lookup across all workspace tab stores for terminal metadata, terminal exit,
  and hidden-workspace callbacks.
- Use `TerminalRuntimeBootstrap.prepare(...)`, the first-class SSH pane runtime bootstrap,
  or restore-specific equivalents that still create normal fresh terminal-like runtime
  handles through the existing runtime registries.
- Keep `ExistingTerminalLaunchMode.deferRestoredSession` as a guard only where restore
  application is intentionally disabled in tests or disabled config paths.
- Use `SessionPersistenceCoordinator` for startup preservation, write suppression,
  debounced metadata writes, reset suppression, and traces.
- Use existing Activity Event and runtime trace redaction. Do not record terminal output,
  raw command text, raw environment dumps, secrets, or large payloads.

## Restore Application Rules

Startup modes:

| Plan mode | Runtime behavior |
| --- | --- |
| `disabled` | Launch fresh default runtime. Preserve saved rows. Do not apply the plan. |
| `emptyDefault` | Launch fresh default runtime. Do not synthesize saved structure. |
| `restored` | Build runtime from restored owner hierarchy and launch valid restored terminal-like panes fresh. |
| `recoveredDefault` | Build recovered usable runtime from the plan and launch only fresh default terminal-like panes, not restored persisted terminal-like panes. |

Application rules:

- Apply the plan once during runtime construction. Do not apply it again after the app
  shell mounts.
- Restore exactly one selected workspace. If the plan's selected workspace is absent,
  use the planner's recovered `base` selection.
- Restore each workspace's selected tab from the planned record.
- Preserve stable IDs for workspaces, workspace tabs, panes, and layout slots exactly as
  planned.
- Keep restored display indexes compact as planned; do not recalculate them from view
  order during startup.
- Restore focus to the planned focused pane when valid. Otherwise use the planned
  terminal-like fallback from `storage-restore.02` and `workspace.03`.
- Restore hidden workspaces as runtime state without preparing visible terminal hosts
  until their terminal panes are launched through the restore launch rule below.
- Do not apply saved window frame/fullscreen metadata in this task unless the existing
  app launch path already owns a safe best-effort hook. Pane and terminal-like restore
  acceptance must not depend on window metadata restore.

## Terminal-Like Launch Rules

Restored local terminal panes start fresh:

```text
restored PaneContentRecord(kind: .terminal)
  -> requestedCWD from restored TerminalPaneContext
  -> TerminalLaunchCWDResolver.resolve(...)
  -> LocalTerminalLaunchRequest
  -> TerminalRuntimeRegistry.prepareLocalTerminal(...)
```

Rules:

- Launch only pane IDs in `SessionRestorePlan.restoredTerminalPaneIDs`.
- Launch each restored terminal-like pane at most once during startup.
- Launch restored terminal-like panes in all restored workspaces, not only the selected
  workspace, because hidden workspace panes still own live runtime state after restore.
- Use saved `effectiveCWD` as the new launch `requestedCWD`; the planner already clears
  stale `reportedCWD` and shell-integration status for restored local terminal contexts.
- If the saved cwd is invalid at launch time, fall back to the default local cwd, keep
  the pane open, and record a restore-specific cwd fallback diagnostic.
- Preserve terminal profile ID and any existing allowlisted sanitized environment values.
- Do not replay the previous startup intent if it was a command-like intent. Restored
  panes start as normal local shells from saved context.
- Do not restore prior progress, notification unread state, command-finished state,
  process identifiers, shell PID, scrollback, or command text.
- Surface creation remains lazy under the existing AppKit/window/size rules. A restored
  terminal may have a prepared runtime handle before its host view is visible.
- Launch failures leave the pane record restored but in the existing terminal failed
  surface/state path, with diagnostics. They must not drop the rest of the workspace.

Restored first-class SSH terminal panes start fresh from saved SSH context:

```text
restored PaneContentRecord(kind: .sshTerminal)
  -> saved SSH pane context
  -> SSH launch/reconnect request
  -> SSH terminal runtime prepares a fresh session
```

Rules:

- Restore only Ibudo first-class SSH panes with valid saved SSH pane context. A plain
  `ssh host` command inside a local terminal remains a local terminal pane and is not
  upgraded.
- Saved SSH context must identify the intended SSH target and any saved startup context
  defined by the first-class SSH pane model. If that context is missing or invalid, keep
  the pane as a restored failed/unavailable SSH pane and record diagnostics instead of
  launching an arbitrary fallback command.
- A restored SSH pane launches a fresh SSH session only. It does not restore the old SSH
  process, remote process state, remote cwd as a local path, scrollback, command text, or
  remote helper process.
- Remote cwd tracking, helper bootstrap, remote file tree, and remote capability restore
  remain `ssh.03` and later work. This task only restores the SSH terminal-like pane as a
  fresh session from saved SSH intent.
- If implementation starts before first-class SSH pane context and runtime support exist,
  `storage-restore.03` is blocked against the current catalog goal. Do not satisfy the
  SSH requirement by launching `ssh` inside a generic local terminal pane.

## SSH Boundary

This task includes only bounded fresh-session restore for already-defined first-class
SSH panes. It does not add general SSH product features.

Required boundary:

- Do not treat arbitrary local terminal panes running `ssh` as Ibudo SSH panes.
- Keep `.sshTerminal` as terminal-like in action/context semantics where it already is.
- Restore-planning warnings for unsupported SSH pane rows remain valid only when the row
  lacks durable first-class SSH context.
- Classify valid first-class `.sshTerminal` rows as launchable restored terminal-like
  panes for this task.
- Leave `ssh.03` with a stable expectation: terminal/pane restore can apply runtime
  structure and fresh-session launch policy without pretending remote cwd is a local path.

## Startup Write Preservation

`storage-restore.03` changes startup from planning-only to plan application, so saved-row
preservation must be narrowed but not removed.

Rules:

- Begin preservation when a restorable plan is passed into runtime construction.
- Suppress writes caused by constructing restored stores, installing restored layouts,
  activating the selected workspace, rendering titlebar/tab projections, preparing
  terminal runtimes, and initial metadata synchronization.
- End preservation after restored runtime state and initial terminal launch attempts have
  been installed.
- The first real user action or accepted terminal metadata change after preservation ends
  writes the full current workspace-aware snapshot.
- A failed restore application must not replace the previous saved session with a partial
  snapshot. Fall back to a usable runtime and preserve rows until the next real durable
  mutation.
- `diagnostics.reset_session_restore` remains the only reset path and still suppresses
  autosave repopulation.

## Diagnostics

Keep existing restore trace names:

```text
storage.session.restore_plan
storage.session.restore_pruned
storage.session.restore_recovered_default
storage.session.write
storage.session.write_skipped
storage.session.write_failed
storage.session.reset
```

Add or extend trace coverage for restore application:

```text
storage.session.restore_apply
storage.session.restore_apply_failed
terminal.restore.launch
terminal.restore.cwd_fallback
terminal.restore.launch_failed
ssh.restore.launch
ssh.restore.context_invalid
ssh.restore.launch_failed
```

Trace attributes may include restore mode, selected workspace ID, workspace count,
workspace tab count, pane count, restored terminal count, restored pane ID, workspace tab
ID, diagnostic code, and sanitized cwd. They must not include terminal output, raw
environment, secrets, command text, or large payloads.

Activity Events:

- Record visible restore application failure or fallback that changes user-visible state.
- Record cwd fallback for restored terminal launch when the saved cwd no longer exists or
  is unreadable.
- Record invalid saved SSH context when a first-class SSH pane cannot launch fresh.
- Reuse existing terminal launch failure Activity Events for failed fresh process launch.
- Reuse existing SSH launch failure Activity Events when first-class SSH runtime support
  defines them.
- Do not record routine successful restore or terminal-like launch as high-volume
  Activity Events.

## Testing And Evidence

SwiftPM/runtime tests:

- Restored owner hierarchy preserves the pane layout and terminal-like pane records needed
  to satisfy the catalog goal.
- Restored hidden workspaces retain terminal-like pane records even when not selected.
- Recovered/default terminal-like panes are not marked as persisted restored terminal-like
  launches.

Component tests:

- `RuntimeLaunchBootstrap` seeds `WorkspaceStore` from a `restored` plan.
- `RuntimeLaunchBootstrap` keeps fresh default runtime for `disabled` and `emptyDefault`
  plans while preserving saved rows.
- A `restored` plan prepares fresh runtime handles for every valid local terminal pane ID
  in `restoredTerminalPaneIDs`.
- Restored terminals use planner-hydrated cwd as launch cwd.
- Invalid restored cwd falls back to default local cwd and records diagnostics.
- Valid first-class SSH pane rows with saved SSH context prepare fresh SSH sessions.
- Invalid first-class SSH context keeps the restored SSH pane open in failed/unavailable
  state and records diagnostics.
- Plain `ssh` commands in local terminal panes are not upgraded to first-class SSH panes.
- Startup construction, workspace activation, projection refresh, and terminal prepare do
  not overwrite saved rows before the first real durable mutation.
- After startup preservation ends, a normal workspace action or accepted terminal metadata
  change writes the full workspace-aware snapshot.
- Restore application failure preserves saved rows and leaves a usable runtime.
- `diagnostics.reset_session_restore` still clears session rows and does not repopulate
  them.
- Unsupported SSH pane rows are deferred only when durable first-class SSH context is
  absent or invalid; valid first-class SSH rows are in scope.

Inspection evidence:

```sh
just session-restore-sqlite-inspection-test
```

The inspection harness must still show workspace-aware session rows before and after a
restart scenario. It must prove restored startup does not delete or flatten
`session_workspaces`, `selected_workspace_id`, `workspace_id`, workspace-tab rows, pane
rows, or layout rows.

Automated non-visual evidence:

- Seed a saved-session fixture containing at least two workspaces, at least two workspace
  tabs, a split layout, local terminal panes with distinct valid cwd values, and a
  first-class SSH terminal pane with valid saved SSH context when that context exists.
- Exercise the startup restore boundary through focused tests, app-host tests, restore
  bootstrap tests, SQLite inspection, traces, debug snapshots, or process/runtime facts.
- Verify through automated non-visual evidence that the selected workspace, selected tab,
  layout, pane IDs, focus, and terminal launch cwd values match the saved plan.
- Verify restored terminal-like panes are fresh sessions and do not contain prior
  process state, scrollback, or command replay.
- Verify an invalid saved cwd falls back safely and records diagnostics.
- Verify invalid saved SSH context fails safely with diagnostics and does not become a
  generic local terminal `ssh` command.

These checks may use automated tests, traces, SQLite inspection, debug snapshots,
process/runtime facts, or other non-visual evidence. UI verification, visual
acceptance, and subjective interaction quality checks remain user-owned only.
Implementation evidence must not claim visual approval unless the user explicitly
provides it.

Final verification should use the repo's `justfile` recipes with coverage disabled and
the shared DerivedData path required by project policy.

## Completion Evidence

`storage-restore.03` is complete when:

```text
App restart applies the workspace-shaped restore plan as the owner hierarchy for pane restore.
Pane layout and open terminal-like panes restore from saved session rows.
Restored local terminals launch fresh processes from saved effective cwd.
Restored first-class SSH panes launch fresh SSH sessions from saved SSH context when valid context exists.
Running terminal/SSH processes, scrollback, command history, command replay, and restored startup commands are not restored.
Invalid restored cwd falls back safely with diagnostics.
Invalid saved SSH context fails safely with diagnostics.
Startup restore does not overwrite saved session rows with fresh default or partial snapshots.
Disabled restore mode leaves saved rows intact and launches fresh default runtime.
```

Implementation notes must also confirm:

- The task routes through completed `workspace.01`, `workspace.02`, and `workspace.03`
  behavior instead of the obsolete flat restore shape.
- Workspace state is used as the completed restore owner hierarchy, not treated as a new
  workspace UX acceptance surface.
- No new storage schema, workspace UI/action surface, SSH picker/config/helper feature,
  browser/file restore, Changes restore, composer restart restore, diagnostics UI, or
  visible reset UI was added.
- Source scans confirm process restore, scrollback restore, command replay, startup-command
  replay, arbitrary environment restore, and SSH process restore were not introduced.
- Existing storage, workspace, terminal lifecycle, terminal metadata, command routing,
  session persistence, and app-shell tests still pass.

## Relationship To Adjacent Tasks

This task consumes:

- `storage-restore.02` for structural session rows, payloads, planner validation, reset,
  diagnostics, and startup preservation.
- `workspace.01` for the runtime `WorkspaceStore`.
- `workspace.02` for workspace actions and visible selected-workspace routing.
- `workspace.03` for workspace-aware session schema and restore-plan shape.
- `terminal.02` for pane-owned local terminal launch and lifecycle.
- `terminal.05` for effective cwd metadata.

This task unblocks:

- `activity-diagnostics.03`, which can expose diagnostics for real restore behavior.
- `ssh.03`, because terminal/pane restore will have a production application path for
  first-class SSH terminal panes without pretending remote cwd is local.

This task must not implement:

- New SSH terminal pane product surface beyond bounded restore of first-class SSH pane
  context.
- `ssh.03` remote cwd tracking.
- `storage-restore.04` composer restore.
- future browser, file-preview, Changes, captured-panel, or multi-window restore.
