# Ibudo Workspace 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Expose runtime workspaces through stable `workspace.*` actions and a compact app-managed titlebar switcher while keeping workspace persistence, shortcuts, and larger workspace UI out of scope.

**Architecture:** Reuse the completed `workspace.01` runtime layer as the source of truth for workspace list, selected workspace, display indexes, `base` invariants, and deletion lifecycle. Add workspace action descriptors and app-side handlers through `ActionRegistry`, project selected workspace metadata into `ActionContextSnapshot`, and host a SwiftUI switcher in the existing app-managed titlebar accessory immediately before the workspace tab strip. Keep session persistence flat and base-compatible until `workspace.03`.

**Tech Stack:** Swift 6, Swift Testing, XCTest, SwiftUI/AppKit, `IbudoCore`, `IbudoPaneRuntime`, `IbudoCommands`, `IbudoAppShell`, `IbudoStorage`, `IbudoTerminalRuntime`, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-06-21-ibudo-workspace-02-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep this task inside `workspace.02: Workspace Actions And Header Switcher`.
- Human-owned UI verification: implementation agents must not claim visual titlebar
  signoff. Automated tests, source scans, AppKit/AX inspection, and build evidence are
  valid implementation evidence; final visual acceptance belongs to the user.
- Do not add `workspace.goto`.
- Do not add default workspace shortcuts or native workspace menus.
- Do not add per-workspace command-palette rows, palette rename prompts, or palette delete confirmation UI.
- Do not add workspace drag reorder, a left workspace sidebar, a full breadcrumb/context header, workspace-specific cwd/env/repo defaults, or multi-window behavior.
- Do not change last-workspace-tab-close policy.
- Do not add `session_workspaces`, `selected_workspace_id`, selected-workspace persistence, legacy `"default"` to `base` migration, multi-workspace restore planning, or runtime restore application.
- Do not add tracing solely for `workspace.02`.
- Do not add diagnostics UI, Activity panel behavior, or persistent diagnostic state.
- Workspace action descriptors must not opt into new activity recording; existing workspace lifecycle recording may be used only as supporting action-routing evidence.
- Trace use is limited to existing dispatch/storage skip paths required by the `.02` guard.
- `base` remains workspace index `1`, always exists, and supports only selection in the switcher.
- Create, select, rename, delete, next, and previous must route through `ActionRegistry` and `ActionDispatcher`; the switcher must not mutate `WorkspaceStore` directly.
- Workspace action descriptors use `.mutatesSession` because they mutate runtime session state, but that flag must not add durable workspace writes in `.02`.
- Existing workspace-tab, pane, terminal, sidebar, composer, focus, and tab-strip behavior remains selected-workspace scoped as delivered by `workspace.01`.
- Project instructions require elevated permissions for Swift, Xcode, XcodeGen, and `just` commands when the executor environment supports explicit escalation.
- Run Xcode tests with `-enableCodeCoverage NO`; `just focused-test` already uses the shared DerivedData path and serial test flags.
- After adding, moving, or deleting source/test files that Xcode must compile, update `project.yml` and run `just generate`.
- Leave unrelated dirty or untracked files untouched.

## Repo Reconciliation

- Verified source spec: `docs/specs/2026-06-21-ibudo-workspace-02-design.md`.
- Verified catalog entry: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `workspace.02` as actions plus compact title/header switcher, depending on `workspace.01`, `app-shell.02`, and `command-system.03`.
- Verified adjacent boundary: `workspace.03` owns `session_workspaces`, selected-workspace persistence, migration from legacy `"default"` payloads, and workspace restore semantics.
- Verified completion tracker: `workspace.01` is complete and `workspace.02` is not started.
- Verified runtime model exists: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift` and `WorkspaceModels.swift` already provide `WorkspaceStore`, `WorkspaceRecord`, `defaultWorkspaceID = "base"`, create/select/rename/delete planning, lifecycle recording, selected tab-store access, and owner lookup.
- Verified app runtime exists: `Ibudo/RuntimeLaunchBootstrap.swift` already assembles `WorkspaceStore`, `WorkspaceRuntimeAccess`, selected-workspace tab-store providers, `IbudoRuntime.createWorkspace`, `selectWorkspace`, and `deleteWorkspace`.
- Verified missing runtime seam: `IbudoRuntime` has no matching `renameWorkspace` entrypoint yet; current tests and trace code call `workspaceStore.renameWorkspace` directly.
- Verified command gap: `IbudoCommands/BuiltInActions.swift` currently registers `workspace_tab.*`, pane, terminal-config, diagnostics, and git descriptors, but no `workspace.*` descriptors or `WorkspaceActionHandlers`.
- Verified context gap: `IbudoCommands/ActionContextSnapshot.swift` currently has `workspaceTab`, focused pane, terminal-like pane, panel, and repo context, but no workspace context.
- Verified Root Search behavior: `ActionRootSearchSource` filters out required-payload actions and shows available payload-free actions. This should make create/next/previous visible when available and keep select/rename/delete hidden without a dedicated workspace search source.
- Verified titlebar host: `AppManagedTitlebarAccessoryTabChromeCoordinator` hosts `WorkspaceTabStripView` as a left titlebar accessory and sizes it from rendered workspace-tab button widths plus the tab create button.
- Verified titlebar tests: `project.yml` currently excludes `WindowAppearancePlanTests.swift` from `IbudoUnitTests` and includes it in `IbudoIntegrationTests`; use the verified integration selector in this plan even though the source spec currently lists the unit selector.
- Verified project membership: production targets use directory sources, SwiftPM tests use `Package.swift` test target paths, and Xcode component/integration tests are explicitly listed in `project.yml`.
- Verified persistence boundary: `SessionPersistenceCoordinator` writes snapshots from a selected `WorkspaceTabStore` provider and `DurableSessionActionPolicy` currently contains workspace-tab and pane actions, not `workspace.*`.
- Verified unsafe legacy write path: selected non-base workspaces can be serialized through the selected `WorkspaceTabStore` provider by legacy flat session writes unless `workspace.02` adds a guard or first changes the writer architecture so that path is impossible.

## File And Ownership Map

- Modify: `IbudoCommands/ActionDescriptor.swift`
  - Owns command category metadata if a workspace category is added.
- Modify: `IbudoCommands/ActionContextSnapshot.swift`
  - Owns `WorkspaceActionContext` and `ActionContextSnapshot.workspace`.
- Modify: `IbudoCommands/BuiltInActions.swift`
  - Owns `WorkspaceActionHandlers`, workspace payload schemas, descriptors, availability wiring, and default unavailable behavior.
- Modify: `IbudoCommands/BuiltInShellActions.swift`
  - Owns copy-action-context formatting for workspace ID, index, and name.
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
  - Owns display category mapping if workspace actions get a new `ActionCategory`.
- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
  - Owns pure next/previous workspace selection behavior if implemented below the app runtime.
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
  - Proves descriptors, schemas, side effects, default availability, and context metadata.
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
  - Proves generic Root Search visibility for payload-free workspace actions and hiding for required-payload actions.
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInShellActionsSwiftPMTests.swift`
  - Proves workspace context formatting.
- Modify: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
  - Proves workspace next/previous wrapping and single-workspace unavailability if that behavior lands in `WorkspaceStore`.
- Create or modify: `Ibudo/WorkspaceActionRuntimeHandlers.swift`
  - Preferred new app-side file for runtime-backed `workspace.*` handlers. Adapt by extending an existing runtime action file if the local pattern is clearer.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  - Owns workspace handler injection, `IbudoRuntime.renameWorkspace`, and selected workspace context projection.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  - Owns workspace-aware action context and the projection refresh model used by titlebar UI.
- Modify: `Ibudo/IbudoApp.swift`
  - Owns main-window switcher model and workspace action dispatch closure.
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
  - Owns post-dispatch refresh logic for `workspace.*` actions if the existing observer only refreshes on `workspace_tab.*`.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  - Owns `WorkspaceSwitcherModel` and `WorkspaceSwitcherItem`.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  - Owns `WorkspaceSwitcherView` and the combined titlebar workspace/navigation view.
- Modify: `IbudoAppShell/AppChrome/AppChromeStyle.swift`
  - Owns compact switcher width, spacing, and titlebar accessory width constants.
- Modify: `IbudoAppShell/Windowing/NativeTitlebarAccessoryTabChromeCoordinator.swift`
  - Owns hosting the combined switcher plus tab strip in the app-managed titlebar accessory.
- Modify: `IbudoAppShell/Windowing/WindowAppearanceController.swift`
  - Owns applying the new titlebar accessory inputs while preserving native-tab fallback behavior.
- Modify as needed for compile: `Ibudo/NativeWorkspaceTabWindowFactory.swift`, `Ibudo/WorkspaceTabNativeWindowCoordinator.swift`, and tests that call `WindowAppearanceController.apply`.
  - Keep changes limited to adapting signatures and preserving existing workspace-tab behavior.
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
  - Proves runtime dispatch, action context, deletion safety, and visible tab-strip refresh.
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
  - Proves projection model refresh across workspace create/select/rename/delete.
- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
  - Proves switcher model dispatch and app-shell projection behavior.
- Modify: `IbudoTests/WindowAppearancePlanTests.swift`
  - Proves app-managed titlebar accessory sizing and placement contracts.
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift` and `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
  - Prove `workspace.*` dispatches do not become durable session writes and any required legacy write guard is narrow.
- Generated/config: `project.yml`
  - Modify only if new Xcode test files are created or target membership changes.

## Action Contract

The exact action IDs and payload keys are contractual:

```text
workspace.create   payload: optional name string
workspace.select   payload: required workspace_id string
workspace.rename   payload: required workspace_id string, required name string
workspace.delete   payload: required workspace_id string
workspace.next     payload: none
workspace.previous payload: none
```

All six descriptors use context `.workspace` and side effects `.mutatesSession`. No descriptor uses `.mutatesExternalState`. Required-payload descriptors remain hidden from generic Root Search by the existing source rule.

Preferred diagnostic codes; adapt wording only if existing tests establish a stronger local convention:

```text
missing_workspace_runtime
missing_workspace_id
workspace_not_found
protected_default_workspace
invalid_workspace_name
single_workspace
workspace_runtime_off_main_thread
workspace_delete_blocked
```

## Task 1: Add Workspace Command Contracts And Context

**Goal:** `IbudoCommands` knows the six `workspace.*` actions and `ActionContextSnapshot` can carry selected workspace ID, index, and name.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/ActionContextSnapshot.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/BuiltInShellActions.swift`
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInShellActionsSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`

**Contract Delta:**

- Add `WorkspaceActionContext` with `id: WorkspaceID`, `index: Int`, and `name: String`.
- Add `workspace: WorkspaceActionContext?` to `ActionContextSnapshot`.
- `ActionContextSnapshot` equality includes workspace context through normal struct equality.
- `ShellActionContextFormatter` includes workspace ID, index, and name in copied context output.
- `ActionContextDeriver.activeContexts(for:)` continues to include `.workspace` for app-level context; no new keymap context is added.
- Add workspace action descriptors for create, select, rename, delete, next, and previous.
- Create has optional `name`; whitespace-only names must remain acceptable at the schema level so runtime can let `WorkspaceStore` generate a name.
- Select, rename, and delete reject missing required payload keys through existing payload validation.
- `workspace.delete` uses `requiresConfirmation: false`; risky confirmation is handler/runtime-driven through the terminal close lifecycle, not descriptor preflight.
- `workspace.create`, `workspace.next`, and `workspace.previous` can appear in generic Root Search when their availability is `.available`.
- Required-payload `workspace.select`, `workspace.rename`, and `workspace.delete` remain hidden from generic Root Search.
- Add pure next/previous workspace selection behavior in `WorkspaceStore` unless implementation keeps it in a runtime helper with equivalent pure test coverage.
- Next and previous wrap at display-order ends when more than one workspace exists.
- Next and previous are unavailable or non-mutating when only `base` exists.

**Required Evidence:**

- Red first:
  - Add SwiftPM tests that fail because `workspace.*` descriptors and workspace context do not exist yet.
  - `swift test --filter IbudoCommandsSwiftPMTests`
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
- Green after implementation:
  - `swift test --filter IbudoCommandsSwiftPMTests`
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
- Expected passing evidence:
  - Built-in registry contains all six action IDs.
  - Select, rename, and delete payload validation rejects missing `workspace_id`; rename also rejects missing `name`.
  - `workspace.delete` descriptor has `requiresConfirmation == false`.
  - All six descriptors report `.mutatesSession` and none report `.mutatesExternalState`.
  - Generic Root Search includes payload-free available workspace actions and excludes required-payload workspace actions.
  - `ActionContextSnapshot` equality changes when workspace ID, display index, or name differs.
  - Workspace context formatter output contains selected workspace ID, index, and name.
  - Copied/formatted action context includes selected workspace ID, index, and name.
  - `ActionContextDeriver.activeContexts(for:)` keeps existing `.workspace` behavior when workspace context is populated and does not add a new keymap context.
  - Pure model or helper tests prove next/previous wrap and single-workspace non-mutation.

**Implementation Guidance:**

- Preferred shape; adapt to existing naming if the command module already has a stronger pattern:
  - `WorkspaceActionHandlers`
  - `workspaceActionDescriptors(actions:)`
  - `workspaceIDPayloadSchema`
  - `workspaceRenamePayloadSchema`
- If a new `ActionCategory.workspace = "Workspace"` is added, update Root Search category mapping so workspace action rows remain in the navigation group.
- Keep unavailable default handlers deterministic and diagnostic-rich so `ActionRegistry.builtIns()` remains safe without app runtime.
- Keep payload schemas in `IbudoCommands`; do not import app runtime or pane runtime into `IbudoCommands`.

**Allowed Freedom:**

- The implementer may keep workspace next/previous logic in `WorkspaceStore` or a small pure helper if tests prove the same behavior.
- Action titles may follow local capitalization conventions, but they must be distinct and searchable.

**Do Not Change:**

- Do not add `workspace.goto`.
- Do not add keymap defaults for workspace actions.
- Do not add command-palette row sources for per-workspace select/rename/delete.
- Do not add persistence policy changes in this task.

**Replan If:**

- Adding a workspace action category requires broad command palette grouping changes beyond a simple enum case and mapping.
- Workspace next/previous cannot be tested without app runtime state.

## Task 2: Route Workspace Actions Through Runtime

**Goal:** Runtime-backed `workspace.*` actions dispatch through `ActionDispatcher`, mutate runtime workspace state through `WorkspaceStore` and the existing delete lifecycle, avoid direct AppShell/storage mutation, refresh selected-workspace projection, and preserve deletion safety.

**Files / Ownership:**

- Create or modify: `Ibudo/WorkspaceActionRuntimeHandlers.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`

**Contract Delta:**

- `ActionRegistry.builtIns(...)` accepts runtime-backed workspace handlers beside shell, workspace-tab, pane, terminal-config, and session-restore handlers.
- `RuntimeLaunchBootstrap.runtime(...)` registers all six workspace handlers.
- `IbudoRuntime.renameWorkspace` delegates to `WorkspaceStore.renameWorkspace` and invalidates selected-workspace projection on success.
- `workspace.create` creates and selects a non-default workspace through `IbudoRuntime.createWorkspace`.
- `workspace.create` with missing `name`, empty `name`, and whitespace-only `name` payloads creates using generated store names rather than rejecting dispatch.
- `workspace.select` selects an existing workspace and refreshes the visible workspace-tab strip.
- `workspace.select` for the already-selected workspace succeeds without extra mutation; workspace list/order, selected workspace, visible tab-strip model, and durable-write count remain unchanged.
- `workspace.rename` renames an existing non-default workspace and refreshes action context.
- `workspace.delete` deletes through `IbudoRuntime.deleteWorkspace`, preserving terminal close confirmation/refusal and cleanup failure behavior.
- `workspace.next` and `workspace.previous` select through display order and wrap.
- Missing workspace IDs, missing payload, missing runtime, protected `base`, empty rename text, and single-workspace navigation return stable unavailable or failed dispatch results without mutation.
- Deleting selected workspace follows `workspace.01`: select the nearest remaining workspace, preferring the previous display-order neighbor.
- `workspace.delete` handler and runtime paths accept `ActionDispatchConfirmation` and pass it through to terminal close as needed.
- Non-risky `workspace.delete` succeeds without a generic descriptor preflight prompt.
- Risky `workspace.delete` returns the terminal close prompt from the runtime.
- Confirmed redispatch passes the prompt ID through `TerminalCloseReason.userConfirmed` and then deletes through workspace lifecycle, destroys owned terminal/runtime state, and updates selection.
- Multi-terminal workspace delete uses the existing repeated per-pane terminal confirmation flow.
- Each prompt uses the existing terminal prompt ID and confirmed redispatch passes that ID through `TerminalCloseReason.userConfirmed(prompt.id)`.
- Each blocked delete prompt leaves workspace list/order, selected workspace, visible tab-strip model, terminal runtime registrations, pane/runtime ownership, and durable-write count unchanged.
- Final delete succeeds only after every required per-terminal confirmation completes and preserves the existing workspace deletion lifecycle.
- `ActionContextSnapshot.workspace` is populated from selected workspace ID, display index, and name.
- Captured command-palette context remains captured. Requests with explicit payloads use their payload.
- Payload-free `workspace.next` and `workspace.previous` resolve from `ActionContextSnapshot.workspace.id` when present.
- If the captured workspace ID is stale or missing, payload-free `workspace.next` and `workspace.previous` return unavailable without mutation.
- Payload-free `workspace.next` and `workspace.previous` fall back to the live selected workspace only when workspace context is absent.
- Payload-free `workspace.next` and `workspace.previous` are unavailable and non-mutating when only one workspace exists.
- Existing workspace-tab, pane, terminal, sidebar, composer, and selected tab routing remain selected-workspace scoped.

**Required Evidence:**

- Red first:
  - Add component tests for runtime dispatch of all six actions through `runtime.actionDispatcher`.
  - Add availability tests through `ActionDispatcher.availability` for no runtime unavailable, single-workspace next/previous unavailable, multi-workspace next/previous available, missing target unavailable, protected `base` rename/delete unavailable, empty rename unavailable, and valid non-default select/rename/delete available.
  - Add Root Search visibility tests where availability affects generic command-palette rows, including payload-free next/previous hidden or unavailable when single-workspace and visible when multi-workspace.
  - Add tests for selected workspace action context after create, select, rename, next, previous, and delete.
  - Add tests proving `workspace.create` with missing `name`, empty `name`, and whitespace-only `name` creates using generated store names.
  - Add a component test proving `workspace.select` for the already-selected workspace succeeds and preserves workspace list/order, selected workspace, tab-strip model, and durable-write count.
  - Add tests for base rename/delete rejection and empty rename rejection.
  - Add tests for delete blocked by terminal confirmation or close failure leaving workspace list and selection unchanged.
  - Add a component test where the command palette captures one workspace, live selection changes, and payload-free `workspace.next` and `workspace.previous` dispatch use the captured workspace context; explicit payload requests still use the payload target.
  - Add a component test where captured workspace context references a stale or missing workspace ID and payload-free `workspace.next` and `workspace.previous` return unavailable without changing selected workspace.
  - Add a component test where only one workspace exists and payload-free `workspace.next` and `workspace.previous` are unavailable and leave selected workspace unchanged.
  - Add a component test where non-risky `workspace.delete` succeeds without generic descriptor preflight confirmation.
  - Add a component test where first risky `workspace.delete` dispatch returns the terminal close prompt and confirmed redispatch passes the prompt ID through `TerminalCloseReason.userConfirmed`, deletes through lifecycle, destroys owned terminal/runtime state, and selects the nearest remaining workspace.
  - Add multi-terminal delete tests for repeated per-pane terminal prompts. For each blocked prompt, prove no partial workspace removal, no terminal destroy, no workspace selection mutation, no visible tab-strip mutation, and no durable write; prove final delete succeeds only after all per-terminal confirmations complete.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'`
- Green after implementation:
  - Same focused Xcode commands pass.
  - `swift test --filter IbudoCommandsSwiftPMTests`
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`

**Implementation Guidance:**

- Follow `WorkspaceTabActionHandlers.storeBacked(...)` and pane action handler patterns.
- Preferred shape; adapt to local style:
  - `WorkspaceActionHandlers.runtimeBacked(runtimeProvider:)`
  - `WorkspaceActionHandlers.storeBacked(workspaceStore:deleteWorkspace:)`
- Handler closures must check `Thread.isMainThread` before entering `MainActor.assumeIsolated`, matching existing app action handlers.
- Use `WorkspaceID(id)` from payload `workspace_id`.
- Trim rename names before calling runtime; whitespace-only names return unavailable before mutation.
- For delete, map `WorkspaceDeletionRuntimeResult.requiresConfirmation` to `ActionDispatchResult.requiresConfirmation` and map failed terminal close to a failed dispatch diagnostic.
- Mirror the existing `CommandRoutingLaunchBootstrap.dispatchWithConfirmation` or Bonsplit pane-close retry flow for confirmed workspace delete instead of adding direct store mutation.
- Reuse existing per-pane terminal prompt IDs for every required terminal close confirmation. Confirmed redispatch must call terminal close with `TerminalCloseReason.userConfirmed(prompt.id)`.
- Post-dispatch refresh observers should refresh projection for `workspace.*` success and safe non-success states that can affect availability.

**Allowed Freedom:**

- Runtime handler code can live in a new `WorkspaceActionRuntimeHandlers.swift` file or beside existing runtime action handlers.
- Exact failure messages may follow local tone if diagnostic codes and non-mutation behavior stay stable.
- Existing workspace lifecycle recording may support action-routing evidence, but workspace action descriptors must not add new activity recording and no `.02`-only trace stream should be introduced.

**Do Not Change:**

- Do not add native menu items or keymap defaults for workspace actions.
- Do not broaden pane or workspace-tab action payloads to target hidden workspaces.
- Do not bypass terminal close confirmation, terminal destroy, or workspace deletion lifecycle.
- Do not add workspace restore or durable workspace writes.
- Do not add diagnostics UI, Activity panel behavior, or persistent diagnostic state.
- Do not change last-workspace-tab-close policy.
- Do not add workspace-specific repo defaults.

**Replan If:**

- Confirmed workspace delete cannot be expressed through the existing action confirmation retry path without changing terminal runtime close contracts.
- Workspace delete needs one aggregate workspace-delete confirmation instead of repeated per-pane terminal prompts; that changes terminal close contracts outside `workspace.02`.
- Projection refresh requires replacing `WorkspaceTabActionContextProjection` with a broader shell projection type.

## Task 3: Add Switcher Model And Dispatcher-Only SwiftUI Control

**Goal:** `IbudoAppShell` has a compact workspace switcher model and SwiftUI control that emits `ActionRequest` values for create, select, rename, and delete without owning runtime mutation.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeStyle.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

**Contract Delta:**

- Add `WorkspaceSwitcherModel` with selected workspace ID and display-ordered items.
- Add `WorkspaceSwitcherItem` with ID, index, name, selected state, and default state.
- Closed switcher button shows selected workspace index and name.
- Popover lists workspaces in display order.
- `base` row exposes only selection.
- Non-default rows expose select, rename, and delete controls.
- Rename uses a local SwiftUI text-entry flow and submits `workspace.rename` only with non-empty trimmed text.
- Delete emits `workspace.delete`.
- Delete dispatch handles `.requiresConfirmation` locally; it must not treat a prompt as a generic failure or mutate switcher model state before confirmation.
- Canceling a delete prompt leaves workspace list/order, selected workspace, visible tab-strip model, terminal runtime registrations, pane/runtime ownership, and durable-write count unchanged.
- Confirming a delete prompt redispatches `workspace.delete` with `.confirmed(prompt.id)`.
- Confirmed delete preserves the runtime terminal-close lifecycle instead of bypassing through direct store mutation.
- `Create Workspace` appears below the workspace list and emits `workspace.create`.
- Switcher dispatch methods produce exact action requests:
  - `workspace.select` with `workspace_id`
  - `workspace.rename` with `workspace_id` and `name`
  - `workspace.delete` with `workspace_id`
  - `workspace.create` with no payload unless a non-empty name is explicitly supplied by the UI
- Dispatch failures stay local to the switcher and do not mutate model state.
- The switcher view has stable compact dimensions and truncates long workspace names instead of resizing the titlebar band.

**Required Evidence:**

- Red first:
  - Add AppShell tests proving model item order, selected item, base-only select controls, non-default controls, and create-at-bottom menu ordering.
  - Add dispatcher-spy tests proving create/select/rename/delete emit `ActionRequest` values and do not require a `WorkspaceStore`.
  - Add switcher dispatch tests where first `workspace.delete` returns `.requiresConfirmation`, cancel leaves switcher/runtime projection state unchanged, and confirm redispatches the same delete request with `.confirmed(prompt.id)`.
  - Add a switcher integration test proving confirmed delete still observes terminal-close lifecycle results and does not directly mutate workspace state.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'`
- Green after implementation:
  - Same focused Xcode command passes.

**Implementation Guidance:**

- Keep model types in AppShell so SwiftUI tests can verify dispatch without app runtime.
- Build the view with SwiftUI `Button`, `Text`, `Image`, `HStack`, `VStack`, `Divider`, `TextField`, `.popover`, and `.sheet` only where needed for focused rename or confirmation UI.
- Use icon buttons for row actions where practical and include accessibility labels.
- Keep cards, large headers, sidebars, and breadcrumb header components out of this task.
- If `WorkspaceTabActionContextProjection` gets a switcher model provider, keep its existing workspace-tab compatibility initializers working.

**Allowed Freedom:**

- Rename can use an inline popover field or a small sheet if tests can still prove the submitted action request.
- The switcher may store transient local editing/error state, but persistent workspace state remains outside the view.

**Do Not Change:**

- Do not call `WorkspaceStore` from AppShell switcher controls.
- Do not add default shortcuts or menu commands.
- Do not add a command-palette workspace row source.
- Do not add workspace reorder controls.

**Replan If:**

- AppShell cannot express the switcher without importing app runtime types.
- SwiftUI control testing requires moving model logic into app-only code.

## Task 4: Host Switcher In The App-Managed Titlebar Accessory

**Goal:** The app-managed titlebar accessory renders `traffic lights | workspace switcher | workspace tabs`, with width accounting for both switcher and tab strip.

**Files / Ownership:**

- Modify: `IbudoAppShell/Windowing/NativeTitlebarAccessoryTabChromeCoordinator.swift`
- Modify: `IbudoAppShell/Windowing/WindowAppearanceController.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeStyle.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify as needed for compile: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Modify: `IbudoTests/WindowAppearancePlanTests.swift`
- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

**Contract Delta:**

- App-managed titlebar mode remains the default.
- Native AppKit tabbing remains disabled in app-managed mode.
- The hosted root view contains the switcher before the existing workspace tab strip.
- Existing `WorkspaceTabStripView` title-driven tab width contract remains intact.
- Accessory width includes switcher width, tab widths, and tab create button width.
- Accessory width remains capped by the same window-width ratio used by the current app-managed accessory.
- Traffic-light clearance remains preserved by the titlebar accessory layout and verified tests.
- Long workspace names truncate inside the switcher button and popover row without expanding titlebar height or breaking tab layout.
- Existing callers that only provide tab-strip data keep a safe placeholder/default switcher or adapt through explicit parameters without changing native-tab fallback behavior.

**Required Evidence:**

- Red first:
  - Update `WindowAppearancePlanTests` to expect accessory width equal to switcher width plus existing tab-strip width, capped at the existing ratio.
  - Add or update tests proving the hosted accessory uses the combined titlebar workspace/navigation view and has the switcher before tab controls.
  - Add app-shell dispatch tests proving hosted titlebar delete dispatch handles `.requiresConfirmation`, cancel leaves state unchanged, confirm redispatches with `.confirmed(prompt.id)`, and confirmed delete preserves terminal-close lifecycle behavior.
  - `just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/WindowAppearancePlanTests'`
- Green after implementation:
  - Same focused Xcode command passes.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'`
- Runtime evidence:
  - `just build-debug-app`
  - Automated AppKit/AX inspection may prove the switcher is hosted before workspace tabs
    in the titlebar accessory. Do not perform or claim human visual verification; the
    user owns final UI acceptance.

**Implementation Guidance:**

- Preferred shape; adapt to compiler pressure:
  - `TitlebarWorkspaceNavigationView`
  - `WorkspaceSwitcherView`
  - `AppChromeStyle.workspaceSwitcherWidth`
  - `AppChromeStyle.titlebarAccessoryWidth(...)`
- Keep `NSTitlebarAccessoryViewController.layoutAttribute = .left`.
- Replace `NSHostingView<WorkspaceTabStripView>` with a hosting view for the combined root, or erase the hosted type only if needed to avoid generic churn.
- Keep `WindowAppearanceController.apply` defaults so tests and secondary window code can compile without runtime workspace data.
- Main `IbudoApp` should pass a live switcher model and workspace action dispatch closure from runtime/projection.
- The dispatch closure should use the same traced command-routing path as the tab strip and should refresh projection after action results.
- The app-shell dispatch bridge must handle `.requiresConfirmation` from `workspace.delete`; cancel leaves state unchanged, and confirm redispatches with `.confirmed(prompt.id)` through the same traced command-routing path.

**Allowed Freedom:**

- The exact compact width can be tuned to fit current chrome, but it must be stable and covered by tests.
- The switcher may use a placeholder model when runtime bootstrap fails.

**Do Not Change:**

- Do not restore the old full content header.
- Do not add a left workspace sidebar.
- Do not enable native AppKit tabbing in app-managed mode.
- Do not change the workspace-tab add/select/close action IDs.
- Do not change last-workspace-tab-close policy.

**Replan If:**

- The titlebar accessory cannot host the combined SwiftUI root without clipping traffic lights on real windows.
- Existing native workspace-tab window behavior requires visible workspace switching in child windows, which would cross into multi-window semantics.

## Task 5: Prove Storage Boundary And Add Required Non-Base Legacy Write Guard

**Goal:** `.02` workspace actions remain runtime-session state only, legacy flat session persistence cannot serialize non-base user-managed workspaces as if they were the old single workspace, and base-compatible legacy flat writes keep existing payload `workspaceID` values as `"default"` until `workspace.03`.

**Files / Ownership:**

- Modify: `Ibudo/SessionPersistenceCoordinator.swift` for the required non-base legacy write guard unless the writer architecture is changed first so selected non-base workspace serialization is impossible.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift` if a guard policy must be injected.
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`

**Contract Delta:**

- `workspace.create`, `workspace.select`, `workspace.rename`, `workspace.delete`, `workspace.next`, and `workspace.previous` are not entries in `DurableSessionActionPolicy`.
- Successful `workspace.*` dispatches do not call `SessionStore.replaceCurrentSession`.
- No `.02` code creates tables, columns, rows, reset behavior, restore plans, or restore application for user-managed workspaces.
- Existing base-compatible workspace-tab and pane persistence remains unchanged while selected workspace is `base`.
- Existing base-compatible legacy flat session writes preserve their current payload `workspaceID` value of `"default"`.
- `.02` does not rewrite persisted flat-session payload `workspaceID` values from `"default"` to `"base"`; that migration belongs to `workspace.03`.
- Storage evidence prefers structured payload decoding in existing session persistence and projection tests, not brittle text matching.
- Because current repo evidence shows selected non-base workspaces can be serialized by the selected `WorkspaceTabStore` provider, add the smallest guard that skips unsafe legacy writes while a non-base workspace is selected unless the writer architecture is changed first to make that unsafe path impossible.
- The guard must:
  - skip only unsafe legacy writes while a non-base workspace is selected,
  - leave workspace list and runtime selection unchanged,
  - preserve base workspace writes,
  - preserve pending base-origin writes even if the selected workspace changes before a debounced write, flush, or termination flush executes,
  - prove the guard evaluates the snapshot/write origin rather than only the workspace selected at execution time,
  - emit a trace skip diagnostic named `non_base_workspace_legacy_session_write` or an equivalent explicit diagnostic,
  - not define restore behavior,
  - not add schema or reset changes.
- A base workspace mutation that schedules a debounced write, direct write, flush, or termination flush remains safe when selection later changes to a non-base workspace before execution.
- That delayed base-compatible write must serialize the base snapshot captured for the write and must not serialize the later selected non-base workspace.
- A non-base-origin snapshot remains blocked even if selection later returns to `base` before the write executes.

**Required Evidence:**

- Red first:
  - Add tests proving `workspace.*` success does not trigger durable session replacement.
  - Add structured payload decoding tests proving base-compatible legacy flat session writes keep existing serialized `workspaceID` values as `"default"`.
  - Add projection/persistence tests proving `.02` does not migrate `"default"` payload workspace IDs to `"base"`.
  - Add non-base selected workspace tests proving legacy flat writes are skipped after workspace-tab or pane mutation write attempts.
  - Add non-base selected workspace tests proving terminal metadata debounced write attempts are skipped after the scheduler runs.
  - Add non-base selected workspace tests proving window metadata schedule/write attempts are skipped.
  - Add non-base selected workspace tests proving direct `writeNow` and `flush` paths are skipped.
  - Add non-base selected workspace tests proving `flushForAppTermination` skips legacy flat writes.
  - Add base selected workspace tests proving workspace-tab, pane, terminal metadata, window metadata, direct `writeNow`/`flush`, and `flushForAppTermination` writes remain preserved.
  - Add pending base-origin tests proving a base workspace mutation schedules a debounced write, selection changes to a non-base workspace before execution, and the executed write preserves the captured base snapshot without serializing the non-base selected workspace.
  - Add pending base-origin tests for direct write, flush, and `flushForAppTermination` paths, or a shared capture/flush helper test that proves the same origin contract for all three execution paths.
  - Add unsafe pending-origin tests proving a non-base-origin snapshot is blocked even if the selected workspace is changed back to `base` before execution.
  - Add capture/flush/origin proof that the guard blocks only unsafe non-base snapshots while preserving base-compatible writes.
  - Add trace proof for `non_base_workspace_legacy_session_write` or an equivalent explicit diagnostic on skipped non-base legacy writes.
  - Update any existing selected-non-base persistence tests to expect skipped legacy writes instead of flat-row serialization.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'`
- Green after implementation:
  - Same focused Xcode commands pass.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`

**Implementation Guidance:**

- Prefer tests that inspect fake session-store replacement counts rather than depending on timing.
- Prefer structured decoding of stored session payloads in the existing `SessionPersistenceCoordinatorTests` and `IbudoAppDispatchSupportSessionPersistenceTests` focused component slices.
- Assert decoded base-compatible flat payloads retain `workspaceID == "default"`; do not assert this through raw substring scans when a typed decoder is available.
- Preferred guard shape is an origin-aware write policy on `SessionPersistenceCoordinator` that receives the write origin and/or captured snapshot from the moment the write is scheduled or initiated.
- Capture the workspace origin and snapshot before debounce, direct write, flush, or termination-flush handoff, then pass that captured origin/snapshot to the guard at execution time.
- Execute captured base-compatible writes even if the selected workspace later changes before the write runs.
- Block captured non-base-origin writes even if the selected workspace later returns to `base` before the write runs.
- Do not use live `workspaceStore.selectedWorkspaceID` as the sole policy input; live selection can be consulted only as supporting context after the captured origin/snapshot has established whether the write is base-compatible.
- Use an explicit trace skip diagnostic such as `non_base_workspace_legacy_session_write`.
- Use existing `storage.session.write_skipped` trace plumbing for the guard; do not add `.02`-specific trace infrastructure.
- Tests for excluded identifiers should use structured registry, schema, and keymap evidence. Avoid embedding raw forbidden literals that would trip final source scans. If raw literals become unavoidable, replan before weakening the scans.
- Keep forbidden schema names out of production and test source where possible so final source scans stay meaningful.

**Allowed Freedom:**

- The guard can live in `SessionPersistenceCoordinator` or a runtime-supplied policy if the behavior and evidence remain narrow.
- The writer architecture can make the unsafe selected-provider path impossible instead of adding a guard, but only if the same non-base skip, trace, and base-preservation evidence passes.

**Do Not Change:**

- Do not add `session_workspaces` or `selected_workspace_id`.
- Do not migrate legacy `"default"` payloads.
- Do not rewrite base-compatible legacy flat payload `workspaceID` values from `"default"` to `"base"` in `.02`.
- Do not make workspace actions durable.
- Do not change restore planning or runtime restore application.
- Do not add workspace-specific repo defaults.

**Replan If:**

- Preventing unsafe non-base writes requires a workspace-aware storage schema.
- The only correct fix would require selected-workspace persistence or restore semantics.

## Task 6: Final Verification And Scope Guard

**Goal:** All acceptance-critical checks pass together, and excluded `workspace.02` scope remains absent from production, tests, and configuration.

**Files / Ownership:**

- Test: SwiftPM command/runtime tests.
- Test: Xcode component and integration tests.
- Test: source scans over production, test, and configuration paths.
- Generated/config: `project.yml` and `Ibudo.xcodeproj` only if source membership changed.

**Contract Delta:**

- The final diff contains an implementation of `workspace.02` only.
- Completion evidence from the catalog is satisfied:
  - all six workspace actions route through `ActionRegistry`,
  - action context includes workspace ID, index, and name,
  - `base` supports only switcher selection and rejects rename/delete availability,
  - switcher appears beside traffic lights and before workspace tabs,
  - `Create Workspace` appears at the bottom of the switcher list,
  - selecting a workspace swaps the visible workspace-tab strip to that workspace's tabs.
- Native menu descriptors expose no `.02` workspace actions.
- Direct SwiftUI `.commands` in `IbudoApp.commands` expose no `.02` workspace actions.
- Excluded scope remains excluded.

**Required Evidence:**

```sh
git diff --check
! rg -n 'workspace\.goto' Ibudo IbudoPaneRuntime IbudoCommands IbudoAppShell IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
! rg -n 'workspace\.(create|select|rename|delete|next|previous|goto)' IbudoStorage/Configuration/IbudoKeymap.swift
! rg -n 'session_workspaces|selected_workspace_id' Ibudo IbudoPaneRuntime IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
! rg -n 'WorkspaceSidebar|workspace sidebar|left workspace sidebar|ContextHeader|breadcrumb header|workspace reorder|workspace drag|multi-window|multiwindow' Ibudo IbudoPaneRuntime IbudoAppShell SwiftPMTests IbudoTests project.yml Package.swift
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests'
just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/WindowAppearancePlanTests'
just build-debug-app
```

Native-menu absence evidence:

```text
Use source scans over existing native-menu paths instead of adding a negative test.
Scan `AppShellViewMenuDescriptor` and the direct SwiftUI `.commands` path in
`IbudoApp.commands`, including `newTabMenuButton`, `commandPaletteMenuButton`, and
`viewMenuCommands`, to confirm no `workspace.*` action enters native menus.
```

Native menu verification must stay on existing paths:

```text
Do not centralize or restructure native menu action ownership for workspace.02.
Keep evidence over the existing native menu paths: AppShellViewMenuDescriptor and the direct SwiftUI `.commands` path in `IbudoApp.commands`, including `newTabMenuButton`, `commandPaletteMenuButton`, and `viewMenuCommands`.
Do not add or modify tests solely to prove native menus lack `workspace.*` actions.
```

Observability evidence:

```text
Prove `workspace.*` descriptors do not opt into new activity recording and do not add diagnostics UI, Activity panel behavior, persistent diagnostic state, or `.02`-only trace infrastructure.
Use existing workspace lifecycle recording only as supporting action-routing evidence.
Use trace assertions only for existing dispatch/storage skip paths, including the non-base legacy write guard.
```

Storage boundary evidence:

```text
Use structured payload decoding in `SessionPersistenceCoordinatorTests` and `IbudoAppDispatchSupportSessionPersistenceTests` to prove base-compatible legacy flat session writes keep existing payload `workspaceID` values as "default".
Prove `.02` does not rewrite legacy flat payload `workspaceID` values from "default" to "base"; migration from legacy "default" payloads remains owned by `workspace.03`.
The final focused component commands for `SessionPersistenceCoordinatorTests` and `IbudoAppDispatchSupportSessionPersistenceTests` must own this evidence.
```

If new Xcode source or test files were added:

```sh
just generate
git diff -- project.yml Ibudo.xcodeproj
```

Runtime titlebar evidence:

```text
Build the debug app and use automated AppKit/AX inspection when practical to confirm the
workspace switcher is in the app-managed titlebar accessory before workspace tabs.
Do not claim human visual verification; the user owns final UI acceptance.
```

**Implementation Guidance:**

- Run `just generate` before focused Xcode tests whenever `project.yml` changes.
- Keep the `WindowAppearancePlanTests` integration selector because current `project.yml` membership places that file in `IbudoIntegrationTests`. Change to the source spec's unit selector only if target membership is intentionally changed and `just generate` is run.
- If a broad focused selector hangs, narrow to the new test methods first, then rerun the full selector after stale worker cleanup.
- Keep final source scans scoped to code, tests, and config paths so docs/spec mentions do not cause false positives.
- Preserve final scan coverage over production, test, and configuration paths to match the source spec unless a stronger spec-compatible alternative is explicitly replanned.
- Tests for excluded identifiers should rely on structured registry, schema, and keymap evidence rather than raw forbidden literals that would create false positives in final scans. If raw literals are unavoidable, replan before weakening the scans.

**Allowed Freedom:**

- Add narrower intermediate test selectors during implementation if they make iteration faster, but final evidence must include the commands above.

**Do Not Change:**

- Do not mark `workspace.02` complete in task-completion docs unless explicitly asked to update completion artifacts.
- Do not commit or create a PR unless explicitly requested.

**Replan If:**

- Final verification shows a necessary fix belongs to `workspace.03`, command-system.04, or a broader app-shell redesign.
- Runtime titlebar evidence contradicts passing AppKit tests.
