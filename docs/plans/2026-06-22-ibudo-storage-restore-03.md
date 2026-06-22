# Ibudo Storage Restore 03 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Apply the workspace-shaped restore plan on app startup so pane layout and local terminal panes restore as fresh sessions from saved effective cwd/context, while preserving the catalog SSH requirement as a hard gate when first-class SSH pane support is unavailable.

**Architecture:** `AppSessionRestoreBootstrap` continues to build the validated workspace-shaped plan. `RuntimeLaunchBootstrap` becomes the production owner of applying that plan by constructing `WorkspaceStore` from restored workspace records, launching only allowed restored terminal-like panes through existing runtime bootstrap seams, and coordinating startup write preservation. Storage remains row transport only; workspace state remains the completed `workspace.03` owner hierarchy; terminal runtime remains a fresh-launch boundary.

**Tech Stack:** Swift 6, SwiftUI/AppKit runtime bootstrap seams, `IbudoPaneRuntime`, `IbudoTerminalRuntime`, `IbudoStorage`, `IbudoDiagnostics`, GRDB, Swift Testing/XCTest, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-06-22-ibudo-storage-restore-03-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep the work inside `storage-restore.03: Terminal And Pane Restore`.
- Consume `workspace.03` as completed session persistence and restore-plan ownership. Do not change workspace schema, workspace actions, workspace switcher UI, workspace shortcuts, workspace native menus, command-palette workspace rows, reorder behavior, last-tab-close policy, multi-window behavior, or durable workspaces outside resettable session state.
- Do not add SQLite tables, migrations, payload versions, reset-table definitions, or storage ownership changes.
- Do not change `SessionRestorePlanner` recovery semantics except for a confirmed bug found while applying the already-defined plan.
- Do not restore terminal or SSH processes, runtime handle identity, PID, scrollback, command history, command replay, previous command text, progress state, notification unread state, composer drafts, startup commands, browser/file-preview/Changes/captured-panel state, diagnostics UI, or visible reset UI.
- Do not satisfy the SSH requirement by launching `ssh` inside a generic local terminal pane.
- Do not implement `ssh.02` or `ssh.03`. If first-class SSH pane context/runtime support is absent, full `storage-restore.03` completion is blocked until that upstream support exists or the catalog/spec scope changes.
- UI verification is user-owned. Agent evidence must be tests, traces, source scans, SQLite inspection, runtime debug snapshots, or other non-visual proof.
- Code should be self-documenting; do not add explanatory comments instead of clear names and structure.
- Run Swift/Xcode/`just` commands with elevated permissions when the executor environment supports explicit escalation.
- Xcode tests must use `-enableCodeCoverage NO`, serial execution, and the shared DerivedData path from `justfile`.
- If new source or test files are added, update `project.yml` and run `just generate`; otherwise keep generated-project churn out of scope.
- Leave unrelated dirty or untracked files untouched.

## Repo Reconciliation

- Verified unstaged source spec: `docs/specs/2026-06-22-ibudo-storage-restore-03-design.md`.
- Verified catalog entry: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `storage-restore.03` as restoring open terminal and SSH panes as fresh sessions from saved effective cwd/context, with layout restore, fresh process launch, no scrollback/process restore, and invalid-cwd diagnostics.
- Verified tracker state: `workspace.03`, `storage-restore.02`, `terminal.02`, and `terminal.05` are complete; `storage-restore.03`, `ssh.02`, and `ssh.03` are not started.
- Verified `workspace.03` completion: workspace-aware schema, `session_workspaces`, selected workspace fields, workspace-shaped `SessionRestorePlan`, restored `WorkspaceStore` construction tests, snapshot projection, write coordination, and SQLite inspection are complete; production restart restore remains deferred.
- Verified `SessionRestorePlan` already exposes `selectedWorkspaceID`, `workspaces`, `restoredTerminalPaneIDs`, `containsRestorableStructure`, and compatibility `selectedTabID`/`tabs` accessors.
- Verified `RuntimeLaunchBootstrap.runtime(...)` accepts `restorePlan` but currently still constructs a fresh `WorkspaceStore`, prepares the fresh selected tab, and uses the plan only to begin startup row preservation.
- Verified `TerminalRuntimeBootstrap.prepareExistingTerminals(in:launchMode:)` prepares only `.terminal` panes in one `WorkspaceTabStore`; `.deferRestoredSession` is only a skip guard.
- Verified `TerminalLaunchCWDResolver` already rejects missing, unreadable, relative, or non-local cwd values and falls back to the default local cwd, but currently records `terminal.cwd.invalid_fallback` rather than restore-specific fallback traces.
- Verified `SessionPersistenceCoordinator` already has `beginApplyingRestore()`, `finishApplyingRestore()`, `beginStartupPreservingSavedSessionRows()`, and `finishStartupPreservation()`.
- Verified `SessionRestorePlanner` currently prunes every pane kind except `.terminal`; `.sshTerminal` is treated as an unsupported known kind and is not marked launchable.
- Verified `SessionPanePayloadV1` persists `sanitizedEnvironmentOverrides` separately and clears `TerminalPaneContext.environmentOverrides`; `SessionRestorePlanner` currently clears restored terminal environment overrides instead of hydrating the saved sanitized values back into launch input.
- Verified `PaneKind.sshTerminal` exists and is terminal-like for action/context semantics, but no first-class SSH pane context, SSH runtime bootstrap, or SSH launch request type exists in the searched production sources.
- Verified existing component tests assert restored plans do not seed production runtime or prepare restored pane handles; those tests are the red-first seam for this task.
- Verified focused component test files are already in `project.yml`: `RuntimeLaunchBootstrapSessionRestoreTests.swift`, `IbudoAppSessionRestoreTests.swift`, `SessionPersistenceCoordinatorTests.swift`, `SessionRestorePlannerTests.swift`, and `TerminalRuntimeBootstrapTests.swift`.
- Verified command recipes in `justfile` use the shared DerivedData path and `-enableCodeCoverage NO` for Xcode workflows; `just session-restore-sqlite-inspection-test` is the existing inspection harness.

## File And Ownership Map

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns production restore application, restored `WorkspaceStore` construction, restored terminal launch orchestration, restore-apply failure behavior, and runtime trace spans for restore application.
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
  Owns restore-specific local terminal preparation across restored tabs/workspaces, cwd fallback reporting, launch failure reporting, and reuse of normal fresh terminal launch requests.
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
  Owns write suppression while restore is applying, startup-row preservation end timing, failure preservation behavior, reset suppression, and skipped/write trace evidence.
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
  Owns restore-plan trace compatibility only if restore-application diagnostics need shared formatting. Do not move plan application into this file.
- Modify: `Ibudo/SessionRestorePlanner.swift`
  Owns the narrow restored local-terminal data path that maps `SessionPanePayloadV1.sanitizedEnvironmentOverrides` into restored terminal launch input, likely `TerminalPaneContext.environmentOverrides`. Do not change recovery semantics, the sanitizer allowlist, or pane classification unless first-class SSH context exists.
- Modify: `Ibudo/SessionRestorePlan.swift`
  Prefer no shape change. Add small derived helpers only if they remove duplicated launch filtering without changing the public contract.
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
  Proves startup uses restored workspace hierarchy, restored local terminal launch, disabled/empty behavior, saved-row preservation, failure safety, and post-preservation writes.
- Modify: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
  Proves restore-specific terminal launch filtering, cwd fallback, at-most-once behavior, environment/profile preservation, and launch failure traces.
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
  Proves apply/preservation suppression and failure/reset behavior where coordinator-level tests are smaller than full runtime tests.
- Modify: `IbudoTests/IbudoAppSessionRestoreTests.swift`
  Proves app restore planning remains compatible with the applied runtime path and trace/activity evidence.
- Modify: `IbudoTests/SessionRestorePlannerTests.swift`
  Proves sanitized environment overrides are hydrated for restored local terminal launch input while raw or denied values remain absent. Add SSH assertions only if first-class SSH context support already exists or a confirmed planner bug is found.
- Modify: `IbudoTests/TestSupport/SessionRestoreFixture.swift`
  Owns multi-workspace, multi-tab, split-layout, valid-cwd, invalid-cwd, and future SSH restore fixtures.
- Modify: `justfile`
  Update the SQLite inspection harness only as needed to prove workspace-aware rows survive restart restore application.
- Discovery: `IbudoStorage/**`, `project.yml`, `Package.swift`
  Confirm they stay unchanged unless new tests are created or a verified membership update is required.

## Contract Shapes

Restore application modes are contractual:

```text
disabled       -> launch fresh default runtime, preserve saved rows, do not apply plan
emptyDefault   -> launch fresh default runtime, do not synthesize saved structure
restored       -> build restored workspace hierarchy and launch valid restored terminal-like panes fresh
recoveredDefault -> build recovered usable runtime, launch only fresh default terminal-like panes
```

Local restored terminal launch is contractual:

```text
restored PaneContentRecord(kind: .terminal)
  -> pane ID is in SessionRestorePlan.restoredTerminalPaneIDs
  -> TerminalLaunchCWDResolver.resolve(...)
  -> LocalTerminalLaunchRequest
  -> TerminalRuntimeRegistry.prepareLocalTerminal(...)
```

Preferred helper names are adaptable. The observable behavior is not: only launchable restored pane IDs launch; each launches at most once; every restored workspace is considered; invalid cwd falls back safely; restored panes remain open when one launch fails.

## Task 1: Verify Preconditions And Block Unsafe Partial Completion

**Goal:** Establish whether full `storage-restore.03` can be completed in the current tree, and prevent a local-terminal-only implementation from being reported as complete when SSH prerequisites are absent.

**Files / Ownership:**

- Discovery: `docs/specs/2026-06-02-ibudo-task-completion.md`
- Discovery: `Ibudo/**`, `IbudoCore/**`, `IbudoPaneRuntime/**`, `IbudoTerminalRuntime/**`, `SwiftPMTests/**`, `IbudoTests/**`

**Contract Delta:**

- Confirm `workspace.03`, `storage-restore.02`, `terminal.02`, and `terminal.05` remain complete.
- Confirm whether first-class SSH pane context and SSH runtime launch support exist.
- If first-class SSH support is still absent, execution may implement and verify the local terminal restore slice, but must mark full `storage-restore.03` completion as blocked.
- If first-class SSH support exists, later tasks must include the bounded SSH restore path without adding SSH product scope.

**Required Evidence:**

- Run:

```sh
rg -n "sshTerminal|SSHTerminal|SSH.*Launch|SSH.*Runtime|sshContext|SSH.*Context" Ibudo IbudoCore IbudoPaneRuntime IbudoTerminalRuntime SwiftPMTests IbudoTests
rg -n -C 4 "storage-restore\\.03|workspace\\.03|ssh\\.02|ssh\\.03" docs/specs/2026-06-02-ibudo-task-completion.md
```

- Expected current evidence: `PaneKind.sshTerminal` and tests exist, but no first-class SSH pane context/runtime launch path exists and `ssh.02` is not started.
- Replan if those scans show a real SSH runtime/context surface; then add bounded SSH restore wiring in Task 6.

**Implementation Guidance:**

- Treat this as a gate, not implementation.
- Do not create SSH runtime, SSH picker, host discovery, SSH config parsing, remote helper bootstrap, or remote cwd support under this plan.

**Allowed Freedom:**

- Executors may add a short implementation-status note later stating only the local-terminal slice is implemented; full `storage-restore.03` remains blocked while the catalog SSH criterion remains blocked.

**Do Not Change:**

- Production source, tests, schema, or docs during this preflight unless the user explicitly asks for tracker updates.

**Replan If:**

- The user changes the catalog/spec to exclude SSH from `storage-restore.03`.
- First-class SSH support lands before implementation starts.

## Task 2: Apply Restored Workspace Hierarchy During Runtime Launch

**Goal:** `RuntimeLaunchBootstrap` uses a `restored` or `recoveredDefault` `SessionRestorePlan` to construct runtime `WorkspaceStore` state instead of always launching a fresh single-base workspace.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Test support: `IbudoTests/TestSupport/SessionRestoreFixture.swift`

**Contract Delta:**

- `disabled` and `emptyDefault` keep the current fresh default runtime path and preserve saved rows when rows exist.
- `restored` builds `WorkspaceStore` from `SessionRestorePlan.workspaces` with the planned `selectedWorkspaceID`.
- `recoveredDefault` builds the recovered planned base workspace when the plan carries recovered structure.
- Runtime workspace IDs, workspace order, selected workspace, selected workspace tab, tab IDs, pane IDs, layout slot IDs, focus state, sidebar state, and pane display indexes match the planned records.
- The restored selected workspace drives `WorkspaceRuntimeAccess`, action context, terminal metadata owner lookup, titlebar/tab projection invalidation, and selected Bonsplit surface registration through existing paths.
- No storage rows are deleted, flattened, or rewritten just because runtime state was constructed.
- No terminal or SSH launch occurs in this task beyond whatever the current fresh default path already does for non-restored modes. Restored pane IDs must have zero prepare requests and no runtime debug snapshots until Task 3 adds the restore-specific launch path.

**Required Evidence:**

- Red first: add the failing tests/assertions first. The selectors below are
  proposed and adaptable to local test naming; after adding each one, run the
  focused selector to observe the expected red failure:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestorePlanSeedsWorkspaceStoreWithoutOverwritingSavedRows'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestorePlanSeedsWorkspaceStoreWithoutPreparingRestoredTerminalHandles'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRecoveredDefaultPlanBuildsRecoveredRuntimeAndPreparesOnlyFreshDefaultTerminals'
```

- Green after implementation:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
```

- Assertions must prove the previous "restore plan does not seed runtime" expectation has been replaced by restored hierarchy assertions, while saved `SessionRowSnapshot` stays unchanged before the first durable mutation.
- Assertions must prove restored pane IDs have no `prepareLocalTerminal` requests and `TerminalRuntimeRegistry.debugSnapshot(for:)` returns no restored snapshots during this task.
- Assertions must prove `recoveredDefault` builds the recovered usable runtime shape and prepares only fresh default terminal handles, not restored persisted launches.

**Implementation Guidance:**

- Prefer a small plan-to-`RestoredWorkspaceRecord` adapter near `RuntimeLaunchBootstrap`, unless an existing app helper already owns that conversion.
- Instantiate `WorkspaceStore` before wiring metadata, exit routing, action registry providers, and workspace runtime access so every closure sees the restored store.
- Guard restored workspace activation with `.deferRestoredSession` or an equivalent restore-specific deferred launch mode while constructing hierarchy. Selected-workspace activation, metadata setup, and projection registration must not route restored panes through the normal fresh `prepareExistingTerminals` path.
- Keep fresh-runtime construction as the fallback for `disabled`, `emptyDefault`, missing selected workspace, or invalid plan conditions that the planner did not recover.
- Record restore-apply failure as a failed restore application, then fall back to a usable fresh runtime while preserving saved rows.

**Allowed Freedom:**

- The conversion helper can live in `RuntimeLaunchBootstrap.swift` or `SessionRestorePlan.swift` if it stays app-internal and does not change the restore-plan contract.
- Recovered-default runtime can reuse the same adapter as restored mode if terminal launch filtering remains distinct.

**Do Not Change:**

- `WorkspaceStore` public behavior unless the current restored initializer cannot represent the plan.
- Workspace UI, commands, shortcuts, menus, schema, payload versions, or reset definitions.

**Replan If:**

- `WorkspaceStore(restoredWorkspaces:selectedWorkspaceID:)` cannot preserve IDs/layout/focus without changing `workspace.03` contracts.
- Applying the plan requires a schema or payload change.

## Task 3: Launch Restored Local Terminal Panes As Fresh Sessions

**Goal:** Restored local terminal panes in every restored workspace launch fresh runtime handles from planner-hydrated cwd, without restoring process state, scrollback, command history, or startup commands.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/SessionRestorePlanner.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Test: `IbudoTests/SessionRestorePlannerTests.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Test support: `IbudoTests/TestSupport/SessionRestoreFixture.swift`

**Contract Delta:**

- Launch only `PaneContentRecord(kind: .terminal)` whose pane ID is present in `SessionRestorePlan.restoredTerminalPaneIDs`.
- Launch restored local terminal panes across all restored workspaces and workspace tabs, not only the selected workspace.
- Launch each restored pane at most once during startup.
- Use the restored pane's planner-hydrated `terminalContext.requestedCWD` as the launch cwd input. The planner derives that value from the previous `reportedCWD ?? requestedCWD` and clears `reportedCWD` before restore launch.
- Restore the saved terminal profile ID into `LocalTerminalLaunchRequest.profileID`.
- Hydrate saved allowlisted sanitized environment values from `SessionPanePayloadV1.sanitizedEnvironmentOverrides` into the restored local terminal launch input, likely restored `TerminalPaneContext.environmentOverrides`, so they reach `LocalTerminalLaunchRequest.environment`.
- Do not restore raw `TerminalPaneContext.environmentOverrides` values that were stripped
  before persistence, denied environment keys, secrets, or arbitrary environment values.
- Do not change `SessionEnvironmentSanitizer`, the allowlist, denied-key behavior, or restore recovery semantics.
- Invalid, missing, unreadable, relative, or non-local cwd falls back to the
  configured default local cwd through the existing cwd resolver.
- Recovered/default panes and panes omitted from `restoredTerminalPaneIDs` are not treated as persisted restored launches.
- A failed launch leaves the restored pane record in runtime state, records diagnostics, and does not drop the rest of the workspace.

**Required Evidence:**

- Red first: add the failing tests/assertions first. The selectors below are
  proposed and adaptable to local test naming; after adding each one, run the
  focused selector to observe the expected red failure:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoredPlanPreparesFreshLocalTerminalHandlesForAllRestoredWorkspaces'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeBootstrapTests/testRestoredTerminalLaunchUsesHydratedCWDAndFallsBackWhenInvalid'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests/testPlannerHydratesOnlySanitizedEnvironmentOverridesForRestoredTerminals'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoredTerminalLaunchRequestUsesOnlySanitizedEnvironment'
```

- Green after implementation:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
```

- Assertions must inspect `LocalTerminalLaunchRequest`, `TerminalRuntimeRegistry.debugSnapshot(for:)`, trace lines, and unchanged session rows before mutation.
- Assertions must prove `LocalTerminalLaunchRequest.profileID` is restored from saved
  terminal context/profile data.
- Assertions must prove saved allowlisted sanitized environment values are restored into
  `LocalTerminalLaunchRequest.environment` from the persisted sanitized environment override
  path. Current names are `SessionPanePayloadV1.sanitizedEnvironmentOverrides` and
  `TerminalPaneContext.environmentOverrides`; adapt exact names if they change, but keep
  this behavior contractual.
- Assertions must prove the planner hydrates only the persisted sanitized values into the
  restored launch input and that the runtime maps that input into
  `LocalTerminalLaunchRequest.environment`.
- Assertions must prove raw/denied environment values are absent from
  `LocalTerminalLaunchRequest.environment`, `TerminalRuntimeRegistry.debugSnapshot(for:)`,
  restore trace lines, and Activity Event diagnostics.

**Implementation Guidance:**

- Prefer adding a restore-specific terminal bootstrap method that accepts restored workspace/tab records plus an allow-list of pane IDs.
- Keep the environment data path narrow: persisted `sanitizedEnvironmentOverrides` may be copied into restored launch input, but no raw persisted `TerminalPaneContext.environmentOverrides` data and no new environment keys may be admitted.
- Reuse `TerminalRuntimeRegistry.prepareLocalTerminal(...)`; do not add a separate restored-process runtime path.
- Keep `prepareExistingTerminals(in:launchMode:)` behavior for normal fresh runtime and user-created tabs.
- Do not use pane startup intent, command text, shell history, or previous process metadata when building launch requests.

**Allowed Freedom:**

- The restore launch method may return a compact result containing launched IDs, skipped IDs, fallback warnings, and failed IDs if that simplifies tracing and tests.

**Do Not Change:**

- Terminal close policy, shell-exit routing, config reload semantics, focus routing, terminal metadata debounce policy, or environment allowlist policy.

**Replan If:**

- Existing terminal runtime registry cannot represent a restored pane failure without destroying the pane record.
- Fresh launch requires restoring command/process state.

## Task 4: Narrow Startup Preservation Around Restore Application

**Goal:** Startup restore suppresses construction and launch side-effect writes, then allows normal durable writes after the restored runtime is safely installed.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Test: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`

**Contract Delta:**

- Begin startup row preservation before applying a restorable plan.
- Mark restore as applying while constructing restored `WorkspaceStore`, activating restored selection, registering projections, preparing restored local terminal runtimes, and handling initial metadata synchronization.
- Suppress writes caused by layout observation, focus observation, titlebar/tab projection refresh, terminal preparation, initial terminal metadata, and app-termination flush during the restore-apply window.
- Finish restore application after restored runtime state and all initial restored local terminal launch attempts have completed or recorded failure.
- Task 4 immediate evidence is local-terminal restore only. Do not require SSH launch/failure proof before Task 6 implements bounded first-class SSH restore.
- Once Task 6 is unblocked, SSH launch and failure side effects are part of restore application and must stay inside the same startup preservation window.
- For successful `restored` application, normal durable user actions and accepted terminal metadata changes after preservation ends write the full workspace-aware snapshot.
- For `disabled` restore mode with saved rows, keep saved rows intact and do not apply the plan.
- If restore application fails, fall back to a usable runtime, record failure, keep saved rows unchanged, and preserve saved rows until the next real durable mutation.
- `diagnostics.reset_session_restore` still clears session rows and suppresses generic autosave repopulation.

**Required Evidence:**

- Red first: add the failing tests/assertions first. The selectors below are
  proposed and adaptable to local test naming; after adding each one, run the
  focused selector to observe the expected red failure:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoreApplicationSuppressesStartupWritesThenAllowsDurableMutation'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoreApplicationFailurePreservesSavedRows'
```

- Green after implementation:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
```

- Evidence must include `storage.session.write_skipped` with `restore_applying` or `startup_preserving_saved_rows`, no `storage.session.write` before restored installation and all initial restored local terminal launch/failure side effects complete, and one full workspace-aware write after a real durable mutation.
- SSH launch/failure write-suppression evidence is deferred to Task 6 because bounded SSH restore owns that behavior.

**Implementation Guidance:**

- Use existing coordinator methods before adding new state.
- Prefer scoped helper functions so `beginApplyingRestore()` and `finishApplyingRestore()` cannot become unbalanced on thrown errors.
- Keep failed restore fallback small: usable fresh default runtime plus saved-row preservation is preferable to partial restored state.

**Allowed Freedom:**

- If tests show the existing preservation model is already sufficient after Task 2 and Task 3, only add the smallest missing lifecycle calls and diagnostics.

**Do Not Change:**

- Reset table membership, reset action ID, durable action catalog, or write debounce delays unless evidence shows the delay itself breaks this restore contract.

**Replan If:**

- Restored runtime installation causes unavoidable writes before the coordinator can be created.
- Preventing partial writes requires changing storage transaction semantics.

## Task 5: Record Restore Application Diagnostics

**Goal:** Restore application, cwd fallback, and launch failure produce trace/activity evidence without logging sensitive terminal data.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift` only if shared warning formatting is required.
- Test: `IbudoTests/IbudoAppSessionRestoreTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`

**Contract Delta:**

- Preserve existing trace names:

```text
storage.session.restore_plan
storage.session.restore_pruned
storage.session.restore_recovered_default
storage.session.write
storage.session.write_skipped
storage.session.write_failed
storage.session.reset
```

- Add or extend restore-application traces:

```text
storage.session.restore_apply
storage.session.restore_apply_failed
terminal.restore.launch
terminal.restore.cwd_fallback
terminal.restore.launch_failed
```

- Trace attributes may include restore mode, selected workspace ID, workspace count, workspace tab count, pane count, restored terminal count, restored pane ID, workspace tab ID, diagnostic code, and sanitized cwd.
- Traces and Activity Events must not include terminal output, raw command text, raw environment dumps, secrets, or large payloads.
- Record Activity Events for restore application failure, cwd fallback that changes launch cwd, and local terminal launch failure.
- Do not record routine successful restore or every successful terminal launch as high-volume Activity Events.

**Required Evidence:**

- Red first: add the failing tests/assertions first. The selectors below are
  proposed and adaptable to local test naming; after adding each one, run the
  focused selector to observe the expected red failure:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoreApplicationRecordsApplyAndLaunchDiagnostics'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeBootstrapTests/testRestoredLaunchDiagnosticsDoNotIncludeRawEnvironmentOrCommandText'
```

- Green after implementation:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppSessionRestoreTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeBootstrapTests'
```

**Implementation Guidance:**

- Prefer existing `RuntimeTraceRecorder.startSpan(...)` and `ActivityLaunchRecorder.append(...)` patterns.
- Redact or omit cwd values that are not already considered safe by existing terminal diagnostics.
- Keep Activity Events user-visible only for degraded restore behavior.

**Allowed Freedom:**

- If existing `terminal.cwd.invalid_fallback` must remain for non-restore cwd inheritance, add restore-specific traces only for restored launch paths.

**Do Not Change:**

- Existing trace names or Activity Event categories unless tests prove an existing name is incorrect for restore application.

**Replan If:**

- Required diagnostics cannot be emitted without exposing secrets or terminal output.

## Task 6: Gate Bounded SSH Restore To Existing First-Class Support

**Goal:** Restore first-class SSH panes only if durable SSH pane context and runtime support already exist; otherwise leave full catalog completion blocked and do not invent SSH scope.

**Files / Ownership:**

- Discovery: `IbudoCore/**`, `IbudoPaneRuntime/**`, `IbudoTerminalRuntime/**`, `Ibudo/**`
- Conditional modify: `Ibudo/SessionRestorePlanner.swift`
- Conditional modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Conditional test: `IbudoTests/SessionRestorePlannerTests.swift`
- Conditional test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`

**Contract Delta:**

- If no first-class SSH context/runtime support exists, no production SSH restore code is added and full `storage-restore.03` remains blocked.
- If support exists, valid `.sshTerminal` rows with saved first-class SSH context are classified as launchable terminal-like restored panes.
- Invalid or missing SSH context leaves the restored SSH pane open in a failed/unavailable state and records diagnostics.
- Plain `ssh host` commands inside local terminal panes remain local terminal panes and are never upgraded.
- Local terminal panes whose prior command text, title, metadata, or context suggests `ssh host` remain `.terminal` panes; that evidence must not promote them to `.sshTerminal` or a first-class SSH restore path.
- Restored SSH launches a fresh SSH session only; it does not restore old SSH process state, remote cwd as local cwd, scrollback, command text, or helper process state.
- SSH restore diagnostics required for full completion are proven only when first-class SSH support exists; if that support is absent, full `storage-restore.03` remains blocked.

**Required Evidence:**

- If blocked, record source evidence from Task 1 and do not claim completion.
- If unblocked, red first: add the failing tests/assertions first. The selectors
  below are proposed and adaptable to local test naming; after adding each one,
  run the focused selector to observe the expected red failure:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests/testPlannerMarksValidFirstClassSSHPanesLaunchable'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoredFirstClassSSHPanePreparesFreshSSHSession'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testInvalidSSHContextFailsSafelyWithoutLocalSSHCommand'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests/testLocalTerminalSSHCommandTextDoesNotBecomeFirstClassSSHRestore'
```

- Required negative assertion, regardless of exact test name: a restored `.terminal` pane with prior command text or context such as `ssh host` stays on the local-terminal restore path, is not classified as `.sshTerminal`, and does not launch generic local `ssh` as a substitute for first-class SSH support.
- Required diagnostics assertion before full completion can be claimed: when first-class SSH support exists, tests or runtime trace evidence must prove `ssh.restore.launch`, `ssh.restore.context_invalid`, and `ssh.restore.launch_failed` are emitted on the bounded SSH restore path.
- Required Activity Event assertion before full completion can be claimed: when first-class SSH support exists, invalid saved SSH context and SSH launch failure record degraded-restore Activity Events without exposing secrets, raw command text, or sensitive SSH context values.
- Required preservation assertion before full completion can be claimed: when first-class SSH support exists, rerun or add Task 4-style startup preservation evidence proving SSH launch/failure side effects stay inside restore application and do not cause `storage.session.write` before preservation is complete.
- If unblocked, green after implementation:

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
```

**Implementation Guidance:**

- Only adapt existing SSH contracts. Do not create new SSH user-facing product behavior.
- Keep SSH diagnostics restore-specific: `ssh.restore.launch`, `ssh.restore.context_invalid`, and `ssh.restore.launch_failed`.
- If no SSH runtime exists, this task is a documented block, not a reason to weaken the catalog requirement.

**Allowed Freedom:**

- If the upstream SSH runtime has different names, map the behavior rather than preserving the preferred test names.

**Do Not Change:**

- SSH picker, host discovery, SSH config parsing, remote helper bootstrap, remote cwd tracking, remote file tree behavior, remote capability behavior, or `ssh.03` scope.

**Replan If:**

- SSH support lands with a context model that cannot be persisted by the existing `workspace.03` payloads.
- The user explicitly accepts local-terminal-only `storage-restore.03` scope.

## Task 7: Update SQLite Inspection And Runtime Evidence

**Goal:** The inspection harness proves workspace-aware saved rows survive restore application and are not flattened, deleted, or overwritten by startup.

**Files / Ownership:**

- Modify: `justfile`
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift` if the existing inspection test should move to the runtime restore seam.

**Contract Delta:**

- `just session-restore-sqlite-inspection-test` seeds or observes a workspace-aware session with at least two workspaces, at least two workspace tabs, a split layout, and restored local terminal panes with distinct cwd values.
- The harness exercises a restart/restore boundary or equivalent runtime bootstrap path.
- The output proves `session_workspaces`, `session_windows.selected_workspace_id`, `session_workspace_tabs.workspace_id`, workspace-tab rows, pane rows, and layout rows remain present after restore application.
- The harness proves restored startup does not replace saved rows with fresh-default or partial snapshots.

**Required Evidence:**

- Red first:
  - First add a failing `storage-restore.03` runtime-restore inspection assertion,
    or an equivalent focused component test if the recipe cannot express the
    assertion yet. If a focused selector is introduced, treat it as proposed and
    adaptable to local test naming, then run it to observe the expected red
    failure. The assertion must require saved workspace rows to survive restore
    application and must fail before implementation.
  - Then run:

```sh
just session-restore-sqlite-inspection-test
```

- Expected red evidence is the new assertion failing because restart/runtime restore application does not yet prove saved-row survival.
- Green after implementation:

```sh
just session-restore-sqlite-inspection-test
```

**Implementation Guidance:**

- Keep the recipe on `IbudoComponentTests`, the shared DerivedData path, serial execution, and `-enableCodeCoverage NO`.
- Prefer extending existing inspection fixtures over creating a second recipe.

**Allowed Freedom:**

- The inspection output format may change if it remains deterministic and shows the required row fields.

**Do Not Change:**

- Storage schema, reset membership, or unrelated `justfile` recipes.

**Replan If:**

- The existing inspection harness cannot exercise runtime bootstrap without becoming an integration test.

## Task 8: Final Non-Visual Verification And Scope Scans

**Goal:** Acceptance-critical tests, inspection, formatting, and source scans prove the implemented slice and prevent excluded work from slipping in.

**Files / Ownership:**

- Verification only: production, test, and configuration paths touched by this plan.

**Contract Delta:**

- When Task 6 is blocked, only the local-terminal restore slice may be reported as implemented.
- Full `storage-restore.03` completion can be claimed only when the local-terminal restore requirements pass and Task 6 is implemented against first-class SSH support with evidence, or the catalog/spec scope changes to exclude SSH.
- UI and visual verification remain user-owned; agent evidence must not include visual
  signoff, screenshots, or subjective interaction acceptance.

**Required Evidence:**

Run after implementation:

```sh
just format
git diff --check
swift test --filter IbudoStorageSwiftPMTests.SessionStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistryTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalMetadataPolicySwiftPMTests
just build-for-testing IbudoComponentTests
xcodebuild test-without-building -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -jobs 1 -only-testing:IbudoComponentTests/SessionRestorePlannerTests -only-testing:IbudoComponentTests/SessionPersistenceCoordinatorTests -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests -only-testing:IbudoComponentTests/IbudoAppSessionRestoreTests -only-testing:IbudoComponentTests/TerminalRuntimeBootstrapTests
xcodebuild test-without-building -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -jobs 1 -only-testing:IbudoComponentTests/TerminalMetadataCoordinatorTests -only-testing:IbudoComponentTests/TerminalRuntimeClosePolicyTests -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests -only-testing:IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests -only-testing:IbudoComponentTests/SessionSnapshotProjectionTests -only-testing:IbudoComponentTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just build-for-testing IbudoIntegrationTests
xcodebuild test-without-building -project Ibudo.xcodeproj -scheme IbudoIntegrationTests -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -jobs 1 -only-testing:IbudoIntegrationTests/StorageLaunchBootstrapTests -only-testing:IbudoIntegrationTests/TerminalMetadataAppHostTests
just session-restore-sqlite-inspection-test
```

Run scoped exclusion scans:

```sh
rg -n "scrollback|commandReplay|replayCommand|startupCommand|startup_commands|command_history|restore.*PID|PID.*restore|process restore|restore process" Ibudo IbudoCore IbudoPaneRuntime IbudoTerminalRuntime IbudoTests SwiftPMTests
rg -n "workspace\\.goto|workspace\\.copy|workspace\\.duplicate|workspace\\.reorder|WorkspaceMenu|workspace shortcut|native workspace menu" Ibudo IbudoCommands IbudoTests SwiftPMTests project.yml
rg -n "SessionEnvironmentSanitizer|sanitizedEnvironmentOverrides|environmentOverrides|LocalTerminalLaunchRequest\\.environment" Ibudo IbudoCore IbudoTerminalRuntime IbudoTests SwiftPMTests
git diff -U0 -- Ibudo IbudoCore IbudoTerminalRuntime IbudoTests SwiftPMTests | rg -n "SessionEnvironmentSanitizer|sanitizedEnvironmentOverrides|environmentOverrides|LocalTerminalLaunchRequest\\.environment|allowlist|allowed|denied|secret|raw"
rg -n "sshTerminal|SSHTerminal|SSH.*Launch|SSH.*Runtime|sshContext|SSH.*Context" Ibudo IbudoCore IbudoPaneRuntime IbudoTerminalRuntime SwiftPMTests IbudoTests
rg -n "LocalTerminalLaunchRequest.*ssh|/usr/bin/ssh|Process.*ssh|previousCommand.*ssh|priorCommand.*ssh|commandText.*ssh|ssh host" Ibudo IbudoCore IbudoPaneRuntime IbudoTerminalRuntime
git diff -U0 -- Ibudo IbudoCore IbudoPaneRuntime IbudoTerminalRuntime IbudoTests SwiftPMTests | rg -n "LocalTerminalLaunchRequest.*ssh|/usr/bin/ssh|ssh host|previousCommand.*ssh|priorCommand.*ssh|commandText.*ssh|SSHConfig|KnownHosts|HostDiscovery|host discovery|remote cwd|remote helper|ssh picker|ssh\\.02|ssh\\.03"
git diff --name-only -- IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseBootstrapper.swift IbudoStorage/Session/SessionRecords.swift IbudoStorage/Session/SessionStore.swift Ibudo/SessionPayloads.swift Ibudo/SessionSnapshotProjection.swift IbudoTests/SessionSnapshotProjectionTests.swift Package.swift project.yml
```

Expected scan evidence:

- No process restore, scrollback restore, command replay, command history restore, startup-command replay, or PID restore is introduced.
- No new workspace UI/action/menu/shortcut/reorder scope is introduced.
- Environment restore changes are limited to hydrating persisted sanitized values into restored local terminal launch input and `LocalTerminalLaunchRequest.environment`.
- No arbitrary environment restore, raw environment restoration, sanitizer allowlist expansion, denied-key relaxation, or secret-bearing diagnostics are introduced.
- Post-implementation SSH capability scans are rerun after restore/runtime edits; if first-class SSH context/runtime support is still absent, full completion remains blocked.
- No production code launches generic local `ssh` as a substitute for first-class SSH restore.
- No local `.terminal` pane with prior command text or context such as `ssh host` is upgraded to `.sshTerminal` or routed through first-class SSH restore; any `ssh host` hits in tests are negative assertions for that behavior.
- No SSH picker, host discovery, SSH config parsing, known-hosts management, remote helper bootstrap, remote cwd tracking, or `ssh.02`/`ssh.03` scope is introduced.
- No storage schema, row-transport, payload version/model, reset membership, package, or project file is changed for this task unless a prior replan explicitly allowed it.

**Implementation Guidance:**

- If broad `xcodebuild` is slow, run `just build-for-testing IbudoComponentTests` and `just build-for-testing IbudoIntegrationTests` once, then use the exact `xcodebuild test-without-building` selector commands above.
- If source scans return expected pre-existing hits, document why each hit is unrelated to this task before claiming completion.

**Allowed Freedom:**

- Add narrower focused selectors before the final command while iterating.

**Do Not Change:**

- Task catalog, task completion tracker, or completion docs unless the user explicitly asks for completion bookkeeping after implementation.

**Replan If:**

- Final verification cannot distinguish local-terminal slice implementation proof from full `storage-restore.03` completion proof.
- Required checks need hosted app behavior not covered by component tests or inspection.

## Final Verification Summary

Completion-defining proof must show:

- App startup applies the workspace-shaped `SessionRestorePlan` as runtime owner hierarchy for `restored` plans.
- Pane layout, workspace IDs, selected workspace, selected workspace tab, tab IDs, pane IDs, focus, and layout slot IDs match the saved plan.
- Restored local terminal panes launch as fresh terminal sessions from planner-hydrated `terminalContext.requestedCWD`.
- Restored launch requests preserve the saved terminal profile ID and saved allowlisted sanitized environment values from the persisted sanitized override path.
- Raw, denied, secret, or arbitrary environment values are not restored and do not appear in trace or Activity Event diagnostics.
- `recoveredDefault` builds a recovered usable runtime and prepares only fresh default terminal handles.
- Restored terminal panes do not restore running processes, scrollback, command history, command replay, previous command text, process IDs, startup commands, progress state, notification unread state, or composer drafts.
- Invalid restored cwd falls back safely and records restore-specific diagnostics.
- Startup restore does not overwrite saved session rows with fresh-default, partial snapshots, or initial restored terminal-like launch/failure side effects.
- `disabled` restore mode leaves saved rows intact and launches a fresh default runtime.
- `diagnostics.reset_session_restore` still clears session rows and does not repopulate them through generic autosave.
- `just session-restore-sqlite-inspection-test` proves workspace-aware rows survive restore application.
- If first-class SSH support exists, restored SSH launch, invalid saved SSH context, and SSH launch failure produce required restore-specific diagnostics and Activity Event evidence before full completion is claimed.
- Post-implementation SSH scans prove no generic local `ssh` launch, no local-terminal `ssh host` upgrade to a first-class SSH pane, and no SSH product-scope features were added.
- When first-class SSH restore remains blocked, only the local-terminal restore slice may be reported as implemented; full `storage-restore.03` remains blocked until first-class SSH restore evidence exists or the catalog/spec scope changes.
