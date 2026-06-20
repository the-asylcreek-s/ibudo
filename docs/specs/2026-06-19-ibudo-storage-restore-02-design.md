# Ibudo Storage Restore 02 Design

Date: 2026-06-19

Task: `storage-restore.02: Structural Session Persistence`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining choices are technical and are constrained by existing docs, current code, and local references: `storage-restore.02` should persist and restore structural app intent without launching restored terminal or SSH processes. Terminal and SSH fresh-session restore remains `storage-restore.03`.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `storage-restore.02` purpose, dependencies, exit criteria, unblocked tasks, and neighboring restore scope.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `storage-restore.01`, `panes-layout.01`, `panes-layout.02`, `panes-layout.03`, `panes-layout.04`, `terminal.02`, `terminal.05`, command-system, and diagnostics foundations.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` for storage ownership, resettable `session_*` state, restore exclusions, startup recovery, and downstream citation rules.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for pane context, focus, terminal-like context, sidebar context, capture, degraded states, and restore boundaries.
- `docs/specs/2026-06-02-ibudo-storage-restore-01-design.md` and completion evidence for GRDB bootstrap, migrations, database recovery, summary APIs, and existing `session_*` tables.
- `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md`, `docs/specs/2026-06-06-ibudo-panes-layout-02-design.md`, `docs/specs/2026-06-11-ibudo-panes-layout-03-design.md`, and `docs/specs/2026-06-11-ibudo-panes-layout-04-design.md` for workspace tabs, split layout snapshots, pane focus/lifecycle, and command-backed pane operations.
- `docs/specs/2026-06-18-ibudo-terminal-05-design.md` and completion evidence for terminal cwd/title metadata, `TerminalPaneContext`, and the rule that restore remains downstream.
- `docs/architecture-decisions/03-persistence-and-restore-model.md`, `20-data-model-and-storage-architecture.md`, `21-startup-and-app-bootstrap-flow.md`, `22-error-handling-and-recovery-model.md`, `23-testing-strategy.md`, `15-workspace-tab-and-pane-operations-architecture.md`, and `18-pane-identity-titles-indexes-and-terminal-metadata.md`.
- Current code in `IbudoStorage`, `IbudoPaneRuntime`, `IbudoAppShell`, `IbudoCommands`, `IbudoTerminalRuntime`, and `Ibudo`.
- Local references in `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}` for startup restore ordering, snapshot validation, stale state pruning, focus preservation, and process-restore exclusions.

## Decision

Implement `storage-restore.02` as a typed session snapshot layer:

```text
successful structural mutation or debounced session metadata change
  -> SessionPersistenceCoordinator
  -> WorkspaceSessionSnapshot projection from WorkspaceTabStore/window state
  -> SessionStore.replaceCurrentSession(...) transaction

app startup
  -> storage bootstrap
  -> SessionRestorePlanner reads session_* rows
  -> validated SessionRestorePlan
  -> component tests prove the plan can build valid structural records
  -> app/runtime restart application remains deferred until `.03`
```

The selected model keeps SQL row ownership and transactions in `IbudoStorage`, keeps versioned JSON payload ownership in the app target, keeps product state ownership in `IbudoPaneRuntime`, and keeps views out of storage writes. This avoids coupling `IbudoStorage` to `IbudoPaneRuntime` while preserving inspectable `session_*` rows.

`storage-restore.02` persists and validates restorable workspace tabs, pane records, layout snapshots, focus state, sidebar state, and window metadata. It may build restored structural records in component tests to prove the rows are usable, but it must not wire app-entrypoint restart application before `.03`. It must not restore or launch terminal processes, SSH processes, terminal scrollback, command replay, startup commands, runtime handles, WKWebView objects, helper processes, composer drafts, maximize state, or transient palette/search UI.

The task-catalog evidence for `.02` remains structural persistence, SQLite inspection, compacted restored indexes, and session-table reset. `storage-restore.03` remains the first task that may enable app restart restore of terminal-like panes as fresh sessions. Treat the catalog's `panes-layout.04` unblocker note as stale because the completion tracker already marks it complete; this task routes through that completed work rather than unblocking it.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Typed `SessionStore` plus restore planner over existing `session_*` tables | Selected | Satisfies the catalog evidence, reuses the completed SQLite/runtime foundations, and keeps terminal runtime restore out of `.02`. |
| Persist one monolithic opaque app snapshot blob | Rejected | Easy to write, but weaker SQLite inspection, poorer reset/debug behavior, and more risk of invalid leaf records poisoning a whole restore. |
| Restore terminals as fresh shells during this task | Rejected | That is the explicit purpose of `storage-restore.03`; doing it here would blur exit criteria and make terminal restore harder to test independently. |

## Scope

Included:

- Add storage-facing row models and `SessionStore` in `IbudoStorage`.
- Add app-facing typed session payload models in the app target.
- Replace current `session_*` rows in one immediate transaction after successful structural mutations.
- Persist layout snapshots as the existing versioned `WorkspaceTabLayoutState` JSON.
- Persist workspace-tab order, selected tab, sidebar state, focus state, pane records, generated/display-title metadata, terminal context needed for later restore, and window metadata.
- Do not persist user-authored title overrides in resettable `session_*` rows unless this task first introduces a non-resettable title store. Session reset must not erase user-authored titles.
- Build structural restore plans when `session.restore_on_startup = "last_session"`; validate them through component tests without wiring app-entrypoint restart application in `.02`.
- Compact restored display indexes while preserving stable workspace-tab IDs, pane slot IDs, and pane content IDs.
- Validate and prune invalid session records; recover valid records into a usable default layout when a layout snapshot is invalid.
- Add reset API that clears only `session_windows`, `session_workspace_tabs`, `session_pane_tabs`, and `session_layout_snapshots`.
- Add restore and persistence traces plus Activity Events for meaningful restore/reset failures or recovery.
- Add non-visual evidence that SQLite rows are inspectable and resettable.

Excluded:

- Fresh terminal/SSH process launch for restored panes.
- Terminal scrollback, process, command history, command replay, and startup-command restore.
- SSH pane implementation.
- Browser/file-preview/Changes runtime restore beyond payload shapes that can accept those pane kinds later.
- Composer draft restore after normal app restart.
- Maximize/zoom persistence.
- User-managed workspace list persistence.
- Diagnostics panel UI, database summary UI, or visible reset UI. The reset action may exist for dispatch and tests, but it must not be command-palette discoverable, menu-backed, or keymap-backed in `.02`.
- Cloud sync, backup, cross-device restore, or UserDefaults-backed restore state.

## Route Through Completed Work

Use the existing foundations directly:

- `IbudoStorage` owns `SessionStore`, raw row transport, GRDB transactions, row clearing, and row-count summary.
- The app target owns versioned payload encoding/decoding because payloads reference `IbudoPaneRuntime` layout and pane models.
- `WorkspaceTabStore` remains the source of truth for tabs, pane records, layout state, sidebar state, and focus state.
- `WorkspaceTabLayoutState` remains the serialized layout format; do not persist raw Bonsplit objects.
- Completed command descriptors keep their existing `.mutatesSession` semantics. A new durable-session persistence policy decides which successful actions require immediate post-dispatch snapshot writes.
- `WorkspaceTabActionContextProjection` and `BonsplitWorkspaceTabSurface.restoreController` rebuild visible split structure from restored store state.
- `TerminalPaneContext.requestedCWD`, `reportedCWD`, `effectiveCWD`, title metadata, profile ID, environment overrides, and startup intent provide the structural terminal context for `.03`.
- `TerminalRuntimeBootstrap.prepareExistingTerminals` must not blindly launch restored terminal panes in `.02`. Add an explicit launch mode so restored terminal runtime startup stays disabled until `storage-restore.03`.
- Activity Events and runtime traces use existing diagnostics policies and redaction.

## Session Tables

Use the existing tables from `storage-restore.01`; add richer typed payloads without changing table names unless migration evidence shows a necessary missing index.

| Table | Row key | Role |
| --- | --- | --- |
| `session_windows` | logical window ID, initially `main-window` | Selected workspace tab, fixed workspace ID, best-effort window metadata. |
| `session_workspace_tabs` | `WorkspaceTabID` | Tab order, sidebar state, focus state, generated/display-title metadata, timestamps. |
| `session_pane_tabs` | `PaneContentID` | Pane order, kind, generated/display-title metadata, terminal/pane context, timestamps. |
| `session_layout_snapshots` | `WorkspaceTabID` | Versioned `WorkspaceTabLayoutState` JSON and layout version. |

## Payload Models

Payloads are versioned JSON encoded through `JSONEncoder`/`JSONDecoder` in the app target. `IbudoStorage` stores and returns payload strings without importing `IbudoPaneRuntime`.

```text
SessionWindowPayloadV1
  version = 1
  workspaceID = "default"
  selectedWorkspaceTabID
  windowFrame
  isMiniaturized
  isFullscreen
  updatedAt
```

`windowFrame`, `isMiniaturized`, and `isFullscreen` are best-effort metadata. Do not persist `NSWindow.windowNumber` or native tab/window runtime IDs as durable identity.

```text
SessionWorkspaceTabPayloadV1
  version = 1
  workspaceID = "default"
  workspaceTabID
  generatedTitle
  lastProgramTitle
  focusedPaneContentID
  lastFocusedTerminalLikePaneContentID
  focusHistory
  sidebarState
  createdAt
  updatedAt
```

Do not persist `ComposerTabState` for normal restart. Do not persist `maximizedPaneContentID`; maximize remains session-only.

```text
SessionPanePayloadV1
  version = 1
  workspaceTabID
  paneContentID
  kind
  generatedTitle
  lastProgramTitle
  terminalContext
  sanitizedEnvironmentOverrides
  browserContext
  filePreviewContext
  changesContext
  capturedPanelContext
  createdAt
  updatedAt
```

Only `terminalContext` is populated in the current product. The other context fields are reserved typed slots for downstream pane kinds and should decode as nil until their tasks define durable context values.

Terminal pane payload rules:

- Persist accepted `requestedCWD`, `reportedCWD`, title metadata, shell integration status as historical metadata, profile ID, and startup intent.
- In `.02`, do not persist raw terminal environment overrides by default. `sanitizedEnvironmentOverrides` remains a typed payload slot for future app-owned non-secret values, but the initial allowlist is empty unless implementation introduces a named key with a projection and restore test.
- Never store arbitrary terminal `environmentOverrides` in SQLite. Drop unclassified inherited shell values, synthesized runtime keys such as `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `IBUDO_PANE_INDEX`, and `IBUDO_SOCKET_PATH`, and secret-like keys containing `TOKEN`, `SECRET`, `PASSWORD`, `KEY`, or `CREDENTIAL`. Use profile IDs or future secret references for secret-bearing configuration.
- Compute a `restoreCWD` from `reportedCWD ?? requestedCWD` during restore planning.
- Hydrate restored structural terminal records with `requestedCWD = restoreCWD`, any allowlisted `sanitizedEnvironmentOverrides` (empty by default in `.02`), `environmentOverrides = [:]` when no allowlisted values exist, `reportedCWD = nil`, and fresh `shellIntegrationStatus = .requested` so old reported cwd or old shell-integration state does not pretend to be live post-restart metadata.
- Preserve generated/display-title metadata and last accepted program title for display fallback. User-authored title overrides require non-resettable storage and must not live only in resettable `session_*` rows.
- Do not persist progress, notification unread state, command-finished state, process IDs, shell PID, scrollback, or command text.

```text
SessionLayoutPayloadV1
  version = 1
  workspaceTabID
  layoutState: WorkspaceTabLayoutState
```

The `session_layout_snapshots.layout_version` column mirrors `layoutState.version` for quick inspection.

## Snapshot Projection

Add a pure projection path:

```text
WorkspaceSessionSnapshot
  window: SessionWindowRecord
  workspaceTabs: [SessionWorkspaceTabRecord]
  paneTabs: [SessionPaneRecord]
  layoutSnapshots: [SessionLayoutRecord]
```

Projection rules:

- Use current `WorkspaceTabStore.tabs` order for workspace-tab positions.
- Use the layout tree's leaf-slot order, then each slot's content order, for `session_pane_tabs.position`; do not rely on stale `paneContents` array order or `slotRecords` array order after moves or reorders.
- Store only pane records referenced by the tab's layout snapshot.
- Drop transient runtime-only state before writing.
- Include one `session_layout_snapshots` row per workspace tab.
- Write the snapshot in one transaction by deleting current `session_*` rows and inserting the new rows.
- Do not write an empty or half-restored snapshot while startup restore is applying.

## Write Policy

Immediate session transaction after successful dispatch:

- Any successful action selected by the durable-session persistence policy, except dedicated reset actions that bypass snapshot autosave.
- Workspace tab create/select/next/previous/goto/close. Workspace-tab rename writes only if this task first introduces non-resettable title storage; otherwise durable user-title restore remains deferred.
- Pane split/close/focus/move/reorder. Pane rename and clear-title writes require reset-safe title storage; otherwise durable user-title restore remains deferred.
- Sidebar persistent mode/width/visibility changes once those are action-backed or store-observed.
- `diagnostics.reset_session_restore` uses `SessionStore.resetSessionRestore()` and suppresses the post-dispatch snapshot observer so the cleared `session_*` rows are not repopulated.

Debounced session transaction:

- Terminal cwd/title metadata accepted by `TerminalMetadataCoordinator`.
- Window frame or fullscreen changes.
- Bonsplit divider geometry changes after drag settles or after a short coalescing delay. Repeated pending geometry/window/metadata changes must coalesce to the latest scheduled reason instead of writing once per callback.

No session write:

- Command palette query text, hover state, transient focus effects, menu availability refresh, layout view mounting, terminal byte streams, terminal progress, terminal notifications, process exit diagnostics, composer drafts, and maximize state.

Do not redefine `.mutatesSession` to mean durable persistence. Completed pane-operation tasks use that flag for running-session mutation, including maximize. Add a narrow durable-session persistence policy that includes workspace-tab selection/navigation, structural pane mutations, pane focus, pane title/display metadata when backed by reset-safe storage, and terminal metadata callbacks; it excludes maximize-only state.

Store-observed layout and focus callbacks must distinguish direct UI/store mutations from mutations already mediated by a successful durable-session action dispatch. A single user action should produce one session write: command-mediated split/focus/close actions write through the post-dispatch observer, while non-command Bonsplit geometry/focus changes write through the callback path. The suppression must be installed in shared command-routing dispatch, including confirmation retry dispatch, not only in individual app call sites, so command palette, shortcuts, menu/strip dispatches, and direct app dispatches share the same one-write behavior.

The persistence coordinator should expose `flush()` for app quit and focused tests.

## Restore Planning

`SessionRestorePlanner` reads session tables after database bootstrap and before runtime assembly.

```text
SessionRestorePlan
  mode: restored | emptyDefault | disabled | recoveredDefault
  containsRestorableStructure
  window
  workspaceTabs
  warnings
```

Planning rules:

- If `session.restore_on_startup = "empty"`, return `disabled` and create the default runtime state without deleting saved rows.
- If no usable session rows exist, return `emptyDefault`.
- Only `restored` and `recoveredDefault` plans carry structural records that `.03` can apply later. `.02` runtime startup must still use normal fresh default `WorkspaceTabStore` construction so injected ID generators and default-state behavior remain unchanged.
- Plan modes remain visible to component diagnostics and write-suppression tests. Runtime/app seeding from persisted rows is deferred to `.03`; `.02` must not add an app/runtime structural-apply flag.
- Decode all payloads as versioned records.
- Reject row/payload identity mismatches with warnings: workspace tab row ID must match payload workspace-tab ID; pane row ID, workspace-tab ID, and kind must match payload pane ID, workspace-tab ID, and kind; layout row workspace-tab ID and `layout_version` must match payload workspace-tab ID and `layoutState.version`.
- Preserve stable IDs when they are unique and valid.
- Recompute workspace-tab display indexes from restored order starting at 1.
- Recompute pane display indexes per workspace tab from restored order starting at 1.
- Do not restore user-authored title overrides from resettable `session_*` rows.
- Recompute generated fallback titles when they match Ibudo-generated defaults.
- Keep last accepted program title as display fallback only, not as a user override.
- Validate each layout snapshot with the restored pane content IDs.
- If a layout snapshot is valid, restore it and preserve its stable pane slot IDs.
- If a layout snapshot is invalid but valid pane records remain, place valid panes into a default single-column layout for that tab, assign deterministic recovery slot IDs, and record a warning.
- If a pane row is invalid, duplicate, references a missing tab, has an unsupported kind, or cannot decode its required context, drop that pane and record a warning.
- During `.02`, only local terminal pane records are decoded into structural plan records. Known future kinds such as `sshTerminal`, `browser`, `filePreview`, `changes`, and `capturedPanel` are pruned with warnings until their runtime restore tasks define durable context handling.
- If a tab has no valid panes after pruning, insert one default local terminal pane record at the configured default cwd.
- If all tabs are invalid, create one default workspace tab with one local terminal pane.
- Only terminal panes decoded from valid persisted terminal rows are classified as restored in the structural plan for `.03` launch gating; recovered/default terminal panes are fresh structural defaults.
- Restore focus to the saved focused pane when valid, otherwise the last terminal-like pane when valid, otherwise the first valid pane.
- Prune focus history to valid pane IDs, deduplicate it in restored recency order, and bound it to the existing focus-history limit.

## Runtime Assembly

`RuntimeLaunchBootstrap.runtime(...)` must not seed restored workspace tabs from persisted rows in `.02`. Restore plans may be built and inspected before runtime assembly, but app restart application belongs to `.03`. The `.02` startup path remains:

```text
bootstrap configuration
bootstrap storage
optionally plan session restore for diagnostics/tests
create WorkspaceTabStore from default state
assemble command routing, diagnostics, terminal registry, and app shell
prepare default/new terminal panes
```

`.02` owns structural restore planning: validating, pruning, compacting indexes, and proving the plan can construct valid structural records in component tests. It does not render restored terminal panes, install terminal runtime entries for restored pane IDs, apply restored window metadata during app launch, or alter the production app-entrypoint restore path. Normal production launch keeps fresh default terminal startup until `.03` enables user-facing restart restore and fresh terminal/SSH launch from saved context.

Newly created panes during the running app session still prepare terminal runtimes through the existing `TerminalRuntimeBootstrap.prepare(...)` path.

## Reset Behavior

Add:

```text
SessionStore.resetSessionRestore()
```

Rules:

- Delete only rows from `session_windows`, `session_workspace_tabs`, `session_pane_tabs`, and `session_layout_snapshots`.
- Do not delete snippets, activity events, notifications, command usage, recent locations, caches, config, keymaps, secrets, runtime logs, or storage recovery events.
- Do not delete user-authored titles. If durable user title overrides are required before reset, store them outside resettable `session_*` rows; otherwise `.02` must defer durable title-override restore.
- After reset, the next launch creates the predefined default workspace tab and pane.
- If reset is invoked while the app is running, rebuild the in-memory store to default state only after the caller explicitly asks for live reset; the storage API itself only clears rows.
- Reset bypasses generic snapshot autosave. The documented reset action is `diagnostics.reset_session_restore`; `storage.session.reset` is the trace/event name. Add a real action descriptor and registry-supplied handler for the reset action, mark it as session-mutating, destructive, confirmation-gated, and not command-palette discoverable, and suppress its post-dispatch persistence observer before clearing rows so the just-cleared `session_*` rows are not immediately repopulated from the current live store.

Visible diagnostics UI for reset remains downstream. Tests can call the store API directly.

## Diagnostics

Runtime traces:

```text
storage.session.write
storage.session.write_skipped
storage.session.write_failed
storage.session.restore_plan
storage.session.restore_pruned
storage.session.restore_recovered_default
storage.session.reset
```

Trace attributes should include row counts, workspace tab count, pane count, layout count, warning count, and diagnostic codes. Do not include terminal output, raw environment dumps, secrets, or large payloads.

Activity Events:

- Record restore warnings that affect visible state, such as dropped panes, invalid layout recovery, unsupported payload versions, and default-session fallback.
- Record reset success/failure when user-triggered; the success and failure paths must both be covered by tests, and the failure path must append an Activity Event before returning a failed reset action result.
- Do not record routine successful autosaves.

Database summary should continue reporting row counts for `session_*` tables so saved layout is inspectable through SQLite and summary tests.

## Testing

SwiftPM storage tests:

- `SessionStore` writes all `session_*` rows for a multi-tab, multi-pane snapshot in one transaction.
- Constraint failures during replacement roll back the full transaction and preserve the previous saved session rows.
- Stored payload strings are inspectable and round-trip without `IbudoStorage` importing pane-runtime types.
- Row counts expose saved window, tab, pane, and layout records.
- `DatabaseSummaryStore.summary(...)` reports non-zero row counts for all four `session_*` tables after a session snapshot write.
- Reset clears only `session_*` tables and preserves all non-session tables reported by `DatabaseSummaryStore.defaultKnownTables` through before/after row-count comparison, including `storage_recovery_events`, `snippets`, `activity_events`, `notification_records`, `command_usage`, `recent_locations`, `git_repo_cache`, `github_cache`, `file_tree_index`, and `search_records`.

SwiftPM pane-runtime tests:

- `WorkspaceTabStore` can be initialized from a restored structural plan.
- Restored focus state prunes missing pane IDs.
- Restored terminal pane records use saved effective cwd as requested cwd and clear reported cwd.
- Composer draft and maximize state are not restored.

App/component tests:

- Stored layout JSON can be decoded into `WorkspaceTabLayoutState`.
- Pane persistence order follows `WorkspaceTabLayoutState.root.leafSlotIDs` and per-slot content order, not `slotRecords` array order.
- Unsupported payload versions are rejected with restore warnings.
- Duplicate IDs, missing tab references, invalid pane kinds, and invalid JSON payloads are pruned.
- Invalid layout snapshots recover valid panes into a default layout, and tabs with no valid panes receive one recovered default local terminal pane.
- `.recoveredDefault` plans preserve warnings so startup diagnostics and Activity Events still explain the recovery.
- Terminal pane payloads with missing, null, or undecodable required `terminalContext` are pruned with warnings and are not treated as restored terminal runtime entries.
- Restored display indexes compact while stable IDs remain unchanged.
- Future restored-terminal launch gating applies only to valid persisted terminal rows, not recovered/default terminal panes.
- Restored terminal contexts clear live-only cwd and shell-integration state before future runtime use.
- Restore planning diagnostics are covered without applying restored tabs or terminal runtime entries for restored pane IDs in `.02`; normal production startup keeps fresh default runtime behavior until `.03`.
- Successful actions selected by the explicit durable-session persistence policy write a session transaction through the coordinator.
- Command-mediated layout/focus mutations and store-observed layout/focus callbacks do not double-write the same split/focus/confirmed-close/move/reorder/move-to-slot/split-with-pane action from command palette, shortcut, menu/strip, or direct app dispatch paths.
- App dispatch-support wrappers route production dispatches through the composed session persistence observer and shared action-mediated observation suppression.
- Startup write-suppression tests prove preexisting `session_*` rows are not overwritten by fresh default runtime state before the first real durable action.
- Failed, unavailable, or confirmation-required actions do not write a snapshot.
- Terminal metadata cwd/title/shell-integration accepted paths invoke the session metadata callback and schedule debounced session persistence only after the store reports an actual terminal-context mutation; stale pane IDs or non-terminal panes must not schedule a session write.
- Startup wiring does not rewrite `session_*` rows when `session.restore_on_startup = "empty"` leaves preexisting rows inspectable.
- Sane saved window metadata is preserved in the structural plan for `.03`; `.02` startup does not apply window metadata and does not rewrite rows or crash when metadata is invalid.
- Restored structural terminal panes do not launch fresh terminal processes in `.02`.
- Bonsplit surfaces can rebuild from restored `WorkspaceTabLayoutState`.
- Existing terminal lifecycle, close confirmation, shortcut routing, command palette, storage bootstrap, and activity tests continue to pass.

Inspection evidence:

```text
inspection_db="$HOME/Library/Developer/Xcode/DerivedData/ibudo-dev/session-restore-02-inspection.sqlite"
IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL="$inspection_db" \
  just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests/testSQLiteInspectionHarnessWritesRowsAtConfiguredDatabaseURL'
sqlite3 "$inspection_db" \
  'select count(*) from session_windows;
   select count(*) from session_workspace_tabs;
   select count(*) from session_pane_tabs;
   select count(*) from session_layout_snapshots;
   select workspace_tab_id, layout_version, substr(payload, 1, 200)
     from session_layout_snapshots
    order by workspace_tab_id;'
```

Inspection evidence must also prove the existing `DatabaseSummaryStore.summary(...)` path reports `session_*` row counts; raw SQLite inspection alone is not sufficient.

Final verification should use the repo's `justfile` recipes with coverage disabled and shared DerivedData as required by project policy. Every direct `swift`, `xcodebuild`, `xcodegen`, and `just` command that wraps them must run with elevated permissions per `AGENTS.md`.

## Completion Evidence

`storage-restore.02` is complete when:

```text
Structural actions write immediate session transactions.
Saved layout can be inspected in SQLite.
Saved layout and row counts are visible through the database summary API.
Restored indexes are compacted while stable IDs remain meaningful.
Reset session restore clears only session tables and preserves all known non-session SQLite table row counts.
Restore planning and startup write-suppression evidence do not launch terminal/SSH processes or rewrite saved session rows.
```

Implementation notes should also confirm:

- Restore planning is versioned and validates payloads before applying them.
- Invalid records are pruned with diagnostics instead of crashing startup.
- Restored terminal and SSH processes are not launched by this task.
- Restored terminal contexts reset live cwd and shell-integration state in the structural plan for `.03`.
- Terminal environment override persistence is absent by default unless a named app-owned allowlist key is introduced with tests; synthesized runtime keys including `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `IBUDO_PANE_INDEX`, and `IBUDO_SOCKET_PATH` remain denied.
- The real `diagnostics.reset_session_restore` action clears session rows without generic autosave repopulating them.
- `diagnostics.reset_session_restore` has no default keymap binding, no generated keymap-template binding, and no menu/native command route in `.02`.
- `diagnostics.reset_session_restore` dispatches by ID but remains absent from command-palette rows, default keymaps, and menu/native routes in `.02`.
- Terminal cwd/title metadata writes are debounced and flushable.
- Composer draft, maximize state, runtime handles, process state, scrollback, and command replay remain excluded.
- Existing storage, pane-runtime, terminal, command, diagnostics, and app-shell tests still pass.

## Relationship To Adjacent Tasks

This task unblocks:

- `storage-restore.03`, which will launch restored terminal and SSH panes as fresh sessions from saved context.
- `storage-restore.04`, treated here as the future composer crash-recovery task, which can make composer recovery explicit without changing normal restart behavior.
- Future file, browser, Changes, and captured panel restore tasks, which can fill the reserved context slots.

This task must not implement:

- terminal process restore
- SSH reconnect
- file preview restore
- browser restore
- Changes pane restore
- diagnostics panel UI
- user-managed workspace persistence
