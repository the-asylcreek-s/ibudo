# Ibudo Workspace 01 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add a real runtime workspace layer above `WorkspaceTabStore` while preserving current single-workspace behavior and keeping workspace UI/actions/persistence out of scope.

**Architecture:** Add `WorkspaceStore` in `IbudoPaneRuntime` as the owner of ordered workspaces, selected workspace state, `base` invariants, and per-workspace tab stores. Then adapt app runtime seams so user-facing tab, pane, and terminal actions target the selected workspace, while runtime-originated terminal callbacks resolve the owning workspace by pane ID. Existing tab-centric session persistence remains compatible with the selected workspace until `workspace.03`.

**Tech Stack:** Swift 6, Swift Testing, XCTest, SwiftUI/AppKit runtime assembly, `IbudoCore`, `IbudoPaneRuntime`, `IbudoCommands`, `IbudoAppShell`, `IbudoTerminalRuntime`, `IbudoStorage`, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-06-20-ibudo-workspace-01-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep `workspace.01` runtime-only.
- Do not add `workspace.*` action descriptors, command palette rows, menu items, shortcuts, or header switcher UI.
- Do not add `session_workspaces`, selected-workspace persistence, legacy `"default"` migration, or restored multi-workspace application.
- Do not add last-tab-close deletes-workspace policy.
- Keep `base` as display index `1`; it always exists and cannot be renamed or deleted.
- Expose a stable default workspace ID for `base`.
- Keep composer, sidebar, focus, layout, pane content, terminal context, and maximize state owned by workspace tabs.
- Do not add new composer or visible sidebar wiring in `workspace.01`; preserve the current tab-owned model fields and selected-context sidebar projection.
- Run SwiftPM and Xcode verification through existing repo commands where practical. Xcode tests must use `-enableCodeCoverage NO`; `just focused-test` already does this and uses the shared DerivedData path.
- Project instructions require elevated permissions for Swift/Xcode/just commands when the executor environment supports them.
- After adding source files that Xcode must compile, run `just generate` before Xcode verification.
- Leave unrelated dirty or untracked files untouched.

## File And Ownership Map

- Create: `IbudoPaneRuntime/Workspaces/WorkspaceModels.swift`
  - Workspace records, operation results, default workspace constants, deletion-plan values.
- Create: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
  - Runtime workspace list, selected workspace, compact indexes, shared ID allocation, owner lookup.
- Create: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
  - Pure model coverage for `WorkspaceStore`.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  - Add adaptable initializer or allocator injection needed for shared ID allocation across owned tab stores.
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`
  - Let workspace-tab handlers use the selected workspace's tab store provider.
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`, `Ibudo/PaneActionRuntimeAvailability.swift`, and `Ibudo/PaneActionRuntimeDispatch.swift`
  - Let pane actions use the selected workspace's tab store provider.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  - Project selected workspace tab-strip/action context and refresh after selected workspace changes.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  - Assemble `WorkspaceStore`, keep compatibility accessors, and wire handlers/coordinators through the selected store.
- Modify: `Ibudo/IbudoApp.swift`
  - Construct app-shell projection, strip fallbacks, and pane focus callbacks through selected-workspace access.
- Modify: `Ibudo/TerminalMetadataCoordinator.swift`
  - Resolve runtime metadata callbacks through pane-owner lookup; sync visible panes only for the selected workspace.
- Modify: `Ibudo/TerminalExitRouter.swift`
  - Resolve process-exit callbacks through pane-owner lookup and preserve last-tab rules per owning workspace tab store.
- Modify: `Ibudo/TerminalConfigReloadCoordinator.swift`
  - Keep reload behavior scoped to the correct selected or owning store; replan if current behavior is intended to be app-wide.
- Modify: `Ibudo/SessionPersistenceCoordinator.swift` and `Ibudo/SessionSnapshotProjection.swift`
  - Keep session writes scoped to the selected workspace's tab store without adding new tables.
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
  - Preserve post-dispatch and mutation-observer behavior after the selected-store adapter is introduced.
- Modify existing tests:
  - `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
  - `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
  - `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
  - `IbudoTests/TerminalMetadataCoordinatorTests.swift`
  - `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
  - `IbudoTests/SessionPersistenceCoordinatorTests.swift`
  - `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`

Avoid creating new component-test files unless existing files become too large. If a new `IbudoTests/...` component test file is created, update `project.yml`, exclude it from `IbudoUnitTests` when appropriate, and run `just generate`.

## Task 1: Add Pure Workspace Runtime Model

**Goal:** `IbudoPaneRuntime` has a tested `WorkspaceStore` that owns workspaces above per-workspace `WorkspaceTabStore` instances.

**Files / Ownership:**

- Create: `IbudoPaneRuntime/Workspaces/WorkspaceModels.swift`
- Create: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
- Create: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`

**Contract Delta:**

- `WorkspaceStore` initializes with selected `base`.
- `base` has index `1`.
- `base` cannot be renamed or deleted.
- Rename rejects missing workspaces, protected `base`, and empty names.
- Rename updates non-default workspace display metadata without changing identity or index.
- Create appends and selects a non-default workspace.
- Delete planning rejects `base` and describes tabs/panes owned by a non-default workspace without removing it.
- Actual workspace removal is deferred to Task 5 and commits only after lifecycle cleanup succeeds.
- Workspace indexes recompact from display order.
- Each workspace owns one `WorkspaceTabStore`.
- Identifiers used outside selected-workspace context stay unambiguous across owned tab stores.
- `PaneContentID` does not collide across workspaces because terminal metadata, terminal registry, and process-exit callbacks are keyed by pane content ID.
- `WorkspaceTabID` does not collide while app-wide tab, surface, native-window, or session helpers still key by workspace tab ID without a workspace ID.
- `PaneSlotID` can remain scoped to its owning tab/layout unless implementation discovers a cross-workspace runtime lookup keyed by slot ID.
- No app/UI/storage code changes in this task.

**Required Evidence:**

- Red first:
  - Add pure model tests proving default initialization creates and selects `base`, `base` has index `1`, and `base` cannot be renamed or deleted.
  - Add pure create/select tests proving create appends and selects a non-default workspace, selecting a missing workspace is non-mutating, and indexes stay compact.
  - Add pure ownership tests proving each workspace owns a distinct `WorkspaceTabStore`, cross-workspace `PaneContentID` values are unique, and `WorkspaceTabID` values are unique for any app-wide helpers that still key by tab ID alone.
  - Add a source-backed assertion or test note that `PaneSlotID` remains scoped to the owning tab/layout, or replan if implementation finds a cross-workspace runtime lookup keyed by slot ID.
  - Add pure rename tests for successful non-default rename, empty-name rejection, missing workspace, and protected `base`.
  - Add a preservation test proving existing tab-owned composer/sidebar model state remains on the owned `WorkspaceTabStore`; do not add composer UI wiring.
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
  - Expected failure before implementation because `WorkspaceStore` does not exist.
- Green after implementation:
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
  - Expected pass.
- After adding source files:
  - `just generate`
  - Expected success.

**Implementation Guidance:**

- Preferred shape, adaptable to repo conventions:
  - `WorkspaceRecord`
  - `WorkspaceStore`
  - `WorkspaceStoreCreateResult`
  - `WorkspaceStoreSelectResult`
  - `WorkspaceStoreRenameResult`
  - `WorkspaceDeletionPlan`
  - `WorkspaceStoreDeleteResult`
- Keep the new model `@MainActor` if it owns `WorkspaceTabStore`.
- Use existing `WorkspaceID` from `IbudoCore`.
- Expose a stable default workspace ID for `base`; leave old `"default"` session payload migration to `workspace.03`.
- If `WorkspaceTabStore` needs allocator changes, keep them narrow and preserve current initializers.
- If deletion result types are introduced here, keep them non-mutating; Task 5 owns cleanup-backed removal.

**Allowed Freedom:**

- The implementer may choose file names under `IbudoPaneRuntime/Workspaces/` if the target remains clear.
- The internal non-default workspace default name can be generated, as long as indexes and identity stay separate.

**Do Not Change:**

- Do not expose any `workspace.*` actions.
- Do not alter storage schemas or session payload versions.
- Do not change current single-workspace launch behavior.
- Do not remove non-default workspace records through a raw delete API in this task.

**Replan If:**

- Shared ID allocation requires broad changes to `WorkspaceTabStore` public API.
- `WorkspaceTabStore` cannot be safely owned by a value `WorkspaceRecord`; switch to a reference-backed record and update tests.

## Task 2: Add Selected-Workspace Runtime Access

**Goal:** App runtime code can ask for the selected workspace tab store and can find the owning store for a pane or workspace tab without knowing the workspace list internals.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

**Contract Delta:**

- Introduce a small app-side access seam over `WorkspaceStore`.
- User-facing action context derives from the selected workspace's selected tab.
- Tab-strip projection reads the selected workspace's `WorkspaceTabStore`.
- Active panel/sidebar action context reads the selected workspace's selected tab.
- App-shell `currentActionContext`, tab-strip fallback, and pane renderer focus callbacks resolve through selected-workspace access instead of a captured legacy tab store.
- Current Bonsplit/native window surfaces resolve from the selected workspace's selected tab unless a window is explicitly bound to a workspace tab.
- Selecting another workspace hides and unfocuses the previous visible surface before refreshing the selected workspace projection.
- Owner lookup can resolve:
  - workspace tab ID -> owning `WorkspaceTabStore`
  - pane content ID -> owning workspace ID, workspace tab ID, and tab store
- Existing tests that instantiate `WorkspaceTabActionContextProjection(workspaceTabStore:)` keep working through a compatibility initializer or get updated in place.

**Required Evidence:**

- Red first:
  - Add focused tests for selected workspace projection, active panel/sidebar context, selected surface/focus handoff, app-shell fallback/focus callback routing, and owner lookup.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'`
  - Expected failure before adapter/projection implementation.
- Green after implementation:
  - Same commands pass.
- Also run:
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
  - Expected pass.

**Implementation Guidance:**

- Preferred shape, adaptable:
  - `WorkspaceRuntimeAccess`
  - `selectedTabStore`
  - `tabStore(containing:)`
  - `paneOwner(for:)`
  - `selectedActionContext(focusedWindowID:)`
  - `selectedBonsplitSurface`
- Keep the seam in the app target if it references AppKit, diagnostics, terminal registry, or projection code.
- Keep pure ownership lookup in `WorkspaceStore` when it only needs runtime model data.
- Replace direct app-surface reads of the legacy single `workspaceTabStore` with selected-workspace accessors or compatibility accessors that always return the selected store.

**Allowed Freedom:**

- The selected-store provider may be a protocol, closure bundle, or concrete helper if tests can exercise it cleanly.

**Do Not Change:**

- Do not add workspace fields to `ActionContextSnapshot`; that is `workspace.02`.
- Do not make `workspace_tab.*` actions target non-selected workspaces by payload.

**Replan If:**

- Projection refresh is tightly coupled to native window/tab coordination and needs a broader bridge than expected.

## Task 3: Route User-Facing Actions Through The Selected Workspace

**Goal:** Existing workspace-tab, pane, and user-facing terminal actions operate only inside the selected workspace.

**Files / Ownership:**

- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
- Modify: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`

**Contract Delta:**

- `workspace_tab.create` mutates only selected workspace's tab store.
- `workspace_tab.next`, `workspace_tab.previous`, and `workspace_tab.goto` navigate only within selected workspace.
- `workspace_tab.close` cannot close tabs in hidden workspaces through the current payload shape.
- Pane split, close, focus, move, rename, clear title, and maximize resolve against selected workspace context.
- User-facing terminal actions such as `terminal.clear` derive terminal-pane context from the selected workspace only.
- Existing `ActionRequest` payload contracts stay unchanged.
- Existing diagnostics for not-found and unavailable cases remain user-facing and stable.

**Required Evidence:**

- Red first:
  - Add component tests with two workspaces whose tab stores both contain deterministic IDs.
  - Include a terminal-action context case where a matching terminal pane exists only in a hidden workspace and the selected workspace result stays unchanged.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'`
  - Expected failure before handlers use selected-store access.
- Green after implementation:
  - Same commands pass.
- Focused SwiftPM guard:
  - `swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests`
  - Expected pass.

**Implementation Guidance:**

- Keep handler factories compatible where possible. A preferred staged path is:
  - introduce provider-backed overloads;
  - keep existing `storeBacked(_ store:)` overloads as adapters for existing tests;
  - migrate runtime assembly to provider-backed overloads.
- Treat payload tab IDs as scoped to selected workspace for `.01`.
- Do not expand payload schemas to carry workspace IDs.

**Allowed Freedom:**

- If a focused selector becomes too broad or slow, split verification into the existing narrower `RuntimeLaunchBootstrapTests+WorkspaceTabs`, `+PaneActions`, and `+PaneOperations` selectors.

**Do Not Change:**

- Do not add new action IDs.
- Do not change default keymaps or menu placement.
- Do not alter command palette discovery.

**Replan If:**

- A current action intentionally reaches across all workspace tabs today and cannot be made selected-workspace scoped without changing user-visible semantics.

## Task 4: Route Runtime-Originated Terminal And Pane Callbacks By Owner

**Goal:** Runtime callbacks update the owning workspace even when it is hidden, while visible sync only affects the selected workspace.

**Files / Ownership:**

- Modify: `Ibudo/TerminalMetadataCoordinator.swift`
- Modify: `Ibudo/TerminalExitRouter.swift`
- Modify: `Ibudo/TerminalConfigReloadCoordinator.swift`
- Modify: `IbudoTests/TerminalMetadataCoordinatorTests.swift`
- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Modify: `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`

**Contract Delta:**

- Accepted cwd/title/shell-integration metadata updates the workspace tab store that owns the pane content ID.
- Metadata from hidden workspaces updates stored records and terminal runtime metadata snapshots.
- Visible pane sync runs only when the owning workspace is selected.
- Process exit routing finds the owning workspace/tab/pane before applying close, replace, or preserve-last-tab policy.
- Last-tab preservation remains per owning workspace tab store.
- Missing owner still records the process exit in the terminal registry and does not crash.

**Required Evidence:**

- Red first:
  - Add tests for metadata delivered to a pane in a non-selected workspace.
  - Add tests for process exit from a pane in a non-selected workspace.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalMetadataCoordinatorTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalConfigReloadCoordinatorTests'`
  - Expected failures before owner lookup routing.
- Green after implementation:
  - Same commands pass.

**Implementation Guidance:**

- Prefer owner lookup by `PaneContentID`; do not infer ownership from selected tab.
- Keep visible sync conditional; hidden workspaces should not mount or focus UI by callback.
- If terminal config reload is app-wide today, preserve that behavior and document the chosen route in tests. If it is selected-context today, keep it selected-context.

**Allowed Freedom:**

- The owner lookup may live in `WorkspaceStore`, the app-side runtime access helper, or both, as long as dependency direction stays clean.

**Do Not Change:**

- Do not launch hidden workspace terminals as part of this task.
- Do not introduce workspace-specific terminal config policy.

**Replan If:**

- Terminal runtime registry identity is not globally unique by `PaneContentID`; this would invalidate the owner lookup assumption.

## Task 5: Add Lifecycle-Safe Workspace Deletion Internals

**Goal:** Non-default workspace deletion cannot bypass existing pane, tab, and terminal lifecycle cleanup.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift` only if existing close helpers need reuse.
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
- Modify: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`

**Contract Delta:**

- Pure runtime deletion validates target and builds a deletion plan without destroying runtimes.
- Pure runtime deletion planning is non-mutating.
- App-side deletion orchestration closes/destroys owned pane and terminal runtime state through existing lifecycle paths.
- If cleanup is blocked or requires confirmation, the workspace list and selection stay unchanged.
- Successful deletion removes the workspace and compacts indexes.
- Successful deletion of a non-selected workspace preserves the current selected workspace.
- Successful deletion of the selected workspace selects the nearest remaining workspace, preferring the previous workspace in display order.
- Successful deletion commits through a cleanup-backed removal path; no raw delete convenience bypasses planning and cleanup.
- `base` deletion remains rejected before any cleanup work starts.

**Required Evidence:**

- Red first:
  - Add pure tests for protected `base`, non-mutating deletion planning, and cleanup-backed commit.
  - Add a pure test proving missing workspace deletion returns not found without mutation.
  - Add pure tests proving selected-workspace deletion chooses the nearest previous workspace and non-selected deletion preserves the current selection.
  - Add component tests with a fake/blocking cleanup path.
  - Add a component success-path test proving every owned tab, pane, and terminal runtime is closed or destroyed through the existing lifecycle path before deletion commits.
  - In both blocked and successful component tests, assert workspace order and selection are unchanged until cleanup finishes.
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`
  - Expected failures before deletion flow exists.
- Green after implementation:
  - Same commands pass.

**Implementation Guidance:**

- Keep destructive cleanup out of the pure model.
- Use a two-phase shape:
  - validate and plan;
  - cleanup through existing lifecycle paths;
  - commit deletion only after cleanup succeeds.
- Existing helpers such as `WorkspaceTabActionHandlers.closeWorkspaceTab(...)` may be reused if they preserve lifecycle behavior and can be scoped to the owning tab store.
- Do not expose a direct store method that removes a non-default workspace without a prior deletion plan.

**Allowed Freedom:**

- Because `workspace.delete` is not exposed in `.01`, the internal deletion API can stay package/internal as long as tests prove the lifecycle contract.

**Do Not Change:**

- Do not add confirmation UI.
- Do not add a visible delete command.
- Do not make last workspace-tab close delete the workspace.

**Replan If:**

- Existing close helpers cannot cleanly distinguish blocked/confirmation-required from completed cleanup.

## Task 6: Preserve Tab-Centric Session Persistence Compatibility

**Goal:** Existing session persistence continues to write the selected workspace's tab store and does not claim durable multi-workspace restore.

**Files / Ownership:**

- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Modify: `Ibudo/SessionSnapshotProjection.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`

**Contract Delta:**

- `SessionSnapshotProjection` still projects one `WorkspaceTabStore`.
- `SessionPersistenceCoordinator` gets the selected workspace's tab store at write time or receives a provider that returns it.
- `workspaceID = "default"` payload compatibility is preserved until `workspace.03`.
- No `session_workspaces` table is created.
- Startup restore planning still preserves saved rows and runtime still starts fresh per `storage-restore.02`.
- Multi-workspace runtime state is not presented as durable.

**Required Evidence:**

- Red first:
  - Add tests proving a selected non-default workspace write snapshots only the selected workspace's tab store.
  - Add a source or SQLite inspection assertion that `session_workspaces` is absent.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'`
  - Expected failures before provider/compatibility updates.
- Green after implementation:
  - Same commands pass.
- Preserve startup behavior:
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'`
  - Expected pass.

**Implementation Guidance:**

- Prefer a provider over storing a stale selected `WorkspaceTabStore` reference in the persistence coordinator.
- Keep snapshot projection unchanged unless a provider requires a small call-site change.
- Do not add workspace IDs to session row keys.

**Allowed Freedom:**

- If selected-workspace snapshotting feels misleading, add explicit trace/diagnostic wording that the write is legacy selected-workspace persistence. Do not add new storage behavior.

**Do Not Change:**

- Do not update schema migrations.
- Do not modify restore planner output shape to contain workspaces.
- Do not clear saved rows during startup.

**Replan If:**

- Existing persistence tests assume there is exactly one `WorkspaceTabStore` field on `IbudoRuntime` and cannot be adapted without broad app API churn.

## Task 7: Diagnostics, Source Hygiene, And Tracker Discipline

**Goal:** Workspace runtime changes have trace evidence, no excluded surfaces slipped in, and completion docs stay accurate.

**Files / Ownership:**

- Modify: `Ibudo/WorkspaceTabTraceRecorder.swift` or create a narrow workspace lifecycle recorder if that is cleaner.
- Modify: `Ibudo/ActivityLaunchRecorder.swift` only if Activity Event context needs existing workspace ID fields.
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+PaneTracing.swift`
- Do not modify: `docs/specs/2026-06-02-ibudo-task-completion.md` until implementation evidence exists.

**Contract Delta:**

- Trace events exist for create/select/rename/delete-request/delete-blocked/delete of workspaces when a recorder is available.
- Activity Events are limited to meaningful failures or recovery-relevant paths.
- No generated UI, actions, keymaps, schema, or restore-workspace behavior appears.
- Completion tracker remains unchanged until verified implementation evidence exists.

**Required Evidence:**

- Focused tracing test:
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`
  - Expected pass with workspace lifecycle trace assertions included in the existing tracing file or suite.
- Exclusion scans:
  - `rg -n '"workspace\\.(create|rename|select|delete|next|previous|goto)"' Ibudo IbudoCommands IbudoStorage IbudoAppShell SwiftPMTests IbudoTests`
  - Expected no production action descriptor or keymap binding. Test strings are allowed only if they assert absence.
  - `rg -n 'session_workspaces|selected_workspace_id' Ibudo IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift`
  - Expected no production schema/payload implementation.
- Hygiene:
  - `git diff --check`
  - Expected pass.

**Implementation Guidance:**

- Keep trace attributes small: workspace ID, index, name, selected workspace-tab ID when present, trace/span IDs through existing recorder infrastructure.
- If adding a new recorder type, keep it in the same dependency direction as existing tab/pane trace recorders.

**Allowed Freedom:**

- Activity Events can be deferred if trace tests cover the meaningful failure paths and no existing Activity Event recorder has a suitable workspace event shape.

**Do Not Change:**

- Do not mark `workspace.01` complete before final verification and a completion evidence doc exist.
- Do not add AI/provenance text to docs.

**Replan If:**

- Existing diagnostics infrastructure cannot represent workspace IDs without schema or contract changes.

## Final Verification

Run these after all tasks are green:

```sh
git diff --check
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalMetadataCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalConfigReloadCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just build-debug-app
```

Expected result:

- All commands pass.
- Xcode test commands use `-enableCodeCoverage NO` through `just`.
- No reusable build state is written to `/private/tmp`.

Run exclusion scans:

```sh
rg -n '"workspace\.(create|rename|select|delete|next|previous|goto)"' Ibudo IbudoCommands IbudoStorage IbudoAppShell SwiftPMTests IbudoTests
rg -n 'session_workspaces|selected_workspace_id' Ibudo IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
rg -n 'WorkspaceSwitcher|workspace switcher|header switcher' Ibudo IbudoAppShell SwiftPMTests IbudoTests
```

Expected result:

- No production workspace action descriptors, keymap bindings, or menu/header UI are added.
- No `session_workspaces` schema/payload implementation is added.
- Test-only absence assertions are acceptable.

After verification, create completion evidence only if implementation is actually complete:

- Create: `docs/specs/2026-06-20-ibudo-workspace-01-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
  - Mark `workspace.01` complete and link the design, plan, completion evidence, and verification commands.

Do not create completion evidence or update the tracker if any acceptance-critical check is skipped or failing.
