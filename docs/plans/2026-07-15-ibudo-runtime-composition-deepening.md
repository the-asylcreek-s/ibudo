# Ibudo Runtime Composition Deepening Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Eliminate the approved high-signal production lint findings by deepening Ibudo's runtime composition and state ownership without changing observable behavior or modifying the stabilized tests.

**Architecture:** Preserve `RuntimeLaunchBootstrap.runtime(...)` and the existing `IbudoRuntime` caller-facing surface while moving feature construction into cohesive composition modules and moving runtime behavior with the state it mutates. Existing bootstrap modules are deepened where they already own the responsibility; new modules are introduced only where ownership is still trapped in `RuntimeLaunchBootstrap.swift`.

**Tech Stack:** Swift 6, AppKit, SwiftUI, XcodeGen, XCTest, SwiftPM, SwiftLint, GRDB, Bonsplit, GhosttyKit.

**Source Spec:** `docs/specs/2026-07-15-ibudo-runtime-composition-deepening-design.md`

---

## Execution Protocol

- Work on the current `fix/test-suite-stabilization` branch.
- Do not create or switch branches or worktrees.
- Do not commit, amend, merge, push, create a pull request, or invoke branch-finishing operations.
- Execute tasks sequentially.
- Each task receives a fresh implementation worker, fresh specification reviewer, and fresh quality reviewer. Do not reuse those agents on another task.
- An agent may fix and re-review findings within its own task.
- Do not dispatch implementation workers in parallel.
- Existing tests are the independent oracle. Do not add, remove, consolidate, or semantically modify tests.
- The only permitted test edit is a compile-only adaptation to an intentionally changed production signature. The plan preserves the existing facade, so expected test changes are zero.
- Existing tests run before and after each production change instead of adding TDD tests.
- Repository-operation restrictions override generic agent instructions to commit.
- Use regular processing speed; do not request expedited service.
- After each task passes specification and quality review, decide whether rebuilding and inspecting `IbudoDebug` adds material runtime evidence. Use Computer Use for launch, restore, focus, browser, or observable runtime risks that tests and builds do not fully prove.
- Treat the currently running production `Ibudo` app from `main` as a read-only behavioral baseline.
- Record out-of-scope findings for the final report; do not fix them.

## Preflight Baseline

Before Task 1:

1. Confirm the current branch and working tree. The approved specification and this plan may be untracked; no unrelated change may be present.
2. Record the lint baseline as structured JSON:
   - 524 total violations;
   - 334 production violations;
   - 190 test violations;
   - 164 errors;
   - 79 production errors;
   - 85 test errors.
3. Run the complete stabilized test and build baseline:

```sh
just unit-test
just component-test
just integration-test
just swiftpm-test
just build-debug-app
```

4. Confirm the test oracle is unchanged:

```sh
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: empty output.

5. If any required baseline test or build fails, diagnose the existing state before implementation. Do not modify tests or proceed with an untrusted oracle.

## File and Ownership Map

### Existing production files

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  - Retains the stable runtime facade and explicit top-level sequencing.
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
  - Owns terminal runtime construction and preparation.
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Owns the single command/action runtime construction path.
- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
  - Retains search model ownership while delegating one rebuild operation.
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  - Owns focus restoration behavior and its named result.
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
  - Owns the Git panel content projection.
- Modify: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
  - Owns the bounds-notification registration lifecycle.

### Preferred new production files

Names are preferred shapes; adapt a filename to an established repo convention only when responsibility remains identical.

- Create: `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Create: `Ibudo/RuntimeComposition/FilesRuntimeComposition.swift`
- Create: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Create: `Ibudo/RuntimeComposition/BrowserRuntimeComposition.swift`
- Create: `Ibudo/RuntimeComposition/RuntimePersistenceComposition.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeFocusComposition.swift`
- Create: `Ibudo/RuntimeComposition/AppShellRestorer.swift`
- Create: `Ibudo/Runtime/IbudoRuntime.swift`
- Create: `Ibudo/Runtime/WorkspacePaneRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/FilesRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/BrowserRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/TerminalToolRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/SessionLifecycleRuntimeCoordinator.swift`
- Create: `Ibudo/FileSearch/FileSearchRebuildCoordinator.swift`

### Expected unchanged

- `Ibudo/IbudoApp.swift`
- `project.yml`, unless `just generate` proves directory membership is insufficient
- `.swiftlint.yml`
- `IbudoTests/**`
- `SwiftPMTests/**`

## Task 1: Name the Focus Restoration Result

**Goal:** Replace the repeated four-value focus restoration tuple with one private named result while preserving focus behavior and traces.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Test oracle: `IbudoTests/FocusTransitionCoordinatorTests.swift` — do not modify.

**Contract Delta:**

- `applyRestore`, `restoreNativeTextInput`, `restoreCapturedResponder`, and `restoreFallbackPane` return one named private result.
- The result carries success, restored owner, restored pane ID, and diagnostic code with the same values as the current tuples.
- No focus transition, responder selection, fallback, trace attribute, or diagnostic behavior changes.
- The production `large_tuple` findings in this file disappear.

**Required Evidence:**

Run before and after:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
swiftlint lint --no-cache IbudoAppShell/Focus/FocusTransitionCoordinator.swift
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused tests pass; no `large_tuple` finding remains in the file; test diff is empty.

**Implementation Guidance:**

- Keep the result private to the focus module.
- Preserve named semantics at call sites; do not replace the tuple with an unstructured array or dictionary.

**Allowed Freedom:**

- Choose the private result type name and member order.

**Do Not Change:**

- Public/internal focus interfaces.
- Tests, trace names, diagnostic strings, responder behavior, or ownership rules.

**Replan If:**

- Removing the tuple requires changing a test-visible or cross-module interface.

## Task 2: Name the Git Panel Content Projection

**Goal:** Replace the ten-value Git content tuple with one private projection value without changing panel presentation or action requests.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Test oracle: `IbudoTests/GitPanelViewTests.swift` — do not modify.

**Contract Delta:**

- `resolvedContent(context:transient:)` returns a named private projection.
- Titles, rows, refresh state, sections, clean state, commit availability, commit controls, history, and stash preview remain identical.
- The production `large_tuple` finding in this file disappears.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
swiftlint lint --no-cache IbudoAppShell/Git/GitPanelModels.swift
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused tests pass; no `large_tuple` finding remains at the content projection; test diff is empty.

**Implementation Guidance:**

- Keep the projection private and immutable.
- Preserve the existing calculation order where it affects transient state.

**Allowed Freedom:**

- Choose the projection type name and initializer style.

**Do Not Change:**

- Git panel rendering, actions, state transitions, labels, or tests.

**Replan If:**

- The projection would need to become a public cross-target model.

## Task 3: Scope File Preview Notification Detachment

**Goal:** Remove only the bounds-change observer registration owned by the file-preview gutter when it reattaches.

**Files / Ownership:**

- Modify: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
- Test oracle: `IbudoTests/FilePreviewPaneViewTests.swift` — do not modify.

**Contract Delta:**

- Reattaching the gutter does not accumulate duplicate bounds-change observations.
- Detachment cannot remove unrelated current or future notifications registered by the same object.
- Gutter visibility and line-number behavior remain unchanged.
- The `notification_center_detachment` finding disappears.

**Required Evidence:**

```sh
just focused-test IbudoIntegrationTests IbudoIntegrationTests/FilePreviewPaneViewTests
swiftlint lint --no-cache IbudoAppShell/FilePreview/FilePreviewTextView.swift
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused integration tests pass; the selected lint finding is absent; test diff is empty.

**Implementation Guidance:**

- Prefer a scoped observer token or exact name/object removal.
- Keep observer lifetime local to the gutter.

**Allowed Freedom:**

- Choose token-based or exact-registration removal according to the existing AppKit observation style.

**Do Not Change:**

- Text layout, scroll behavior, rendering, or preview content behavior.

**Replan If:**

- Existing tests do not exercise reattachment and the chosen implementation cannot be reasoned safe from NotificationCenter semantics. In that case, use targeted runtime inspection rather than adding a test.

## Task 4: Deepen File Search Rebuild Execution

**Goal:** Move the 313-line rebuild execution out of `FileSearchRuntimeStore.enqueueRebuild(...)` into a state-owning rebuild module while preserving cancellation, storage gates, traces, activities, and model state.

**Files / Ownership:**

- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
- Create: `Ibudo/FileSearch/FileSearchRebuildCoordinator.swift` or an equivalent state-owning module.
- Test oracle: `IbudoTests/FileSearchRuntimeTests.swift` — do not modify.

**Contract Delta:**

- `FileSearchRuntimeStore` continues to decide when a rebuild starts and which model/root is current.
- The rebuild module owns one rebuild's asynchronous queued/indexing/replace/finalization flow.
- Cancellation before queued status, cancellation during indexing, stale epoch rejection, write-gate ordering, success/failure activity, trace emission, and token-based completion remain unchanged.
- `enqueueRebuild(...)` no longer violates `function_body_length` or `cyclomatic_complexity`.
- New production files contain no lint violations.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
swiftlint lint --no-cache Ibudo/FileSearch/FileSearchRuntimeStore.swift Ibudo/FileSearch/FileSearchRebuildCoordinator.swift
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused tests pass; selected function findings are absent; new file is lint-clean; test diff is empty.

**Implementation Guidance:**

- Preserve the current actor and detached-task semantics.
- Pass a cohesive operation context rather than a long list of unrelated closures.
- Keep model acceptance and selected-tab decisions in the store unless moving their state produces a genuinely deeper module.

**Allowed Freedom:**

- Choose the coordinator's internal result type and whether completion is callback- or async-return-based.

**Do Not Change:**

- Search ranking, index schema, stored records, trace names, diagnostic codes, activity text, or tests.

**Replan If:**

- Extraction requires changing `FileSearchIndexStore` schema/interface or the public `FileSearchRuntimeStore` interface.

## Task 5: Isolate the Stable Ibudo Runtime Interface

**Goal:** Move `IbudoRuntime` intact out of `RuntimeLaunchBootstrap.swift` so later state-owning extraction can proceed without mixing runtime behavior and launch composition.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/Runtime/IbudoRuntime.swift`
- Discovery: private helper values adjacent to `IbudoRuntime` that must move with it.

**Contract Delta:**

- `IbudoRuntime` retains the same initializer, properties, methods, actor isolation, and test-visible access.
- No method is redesigned in this task.
- Supporting private types move only when required to keep the runtime cohesive and compiling.
- Preserve all private mutable runtime state. Allow only these cross-file construction or stateless-policy seams to become module-internal:
  - the unchanged `IbudoRuntime` initializer;
  - `beginCwdSensitiveTmuxWork`, `finishCwdSensitiveTmuxWork`, `scheduleTmuxContextRefreshIfNeeded(for:)`, and `recordChangesPaneCaptureUnavailable`, which existing bootstrap-owned closures invoke through the initialized runtime;
  - the `CommandUsageScoreCache` type and its two runtime wait methods while its mutable storage remains private and bootstrap-only APIs remain fileprivate;
  - shared nvim target/trace value types and their existing static resolver helpers;
  - `refreshCommandPaletteResultsIfOpen`;
  - the root browser focus-suppression predicate while its subordinate inspection helpers remain private.
- Runtime-only tmux geometry/result helpers, nvim capability helpers, and tmux/nvim context predicates move beside `IbudoRuntime` and retain private or fileprivate ownership.
- Shared nvim trace storage remains private behind an explicit fileprivate initializer with the original synthesized parameter order and types.
- Keep the canonical browser focus-suppression implementation in launch composition; do not duplicate browser or nvim policy.
- Generated project membership includes the new file through the existing `Ibudo` directory source.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just build-debug-app
git diff --name-only -- IbudoTests SwiftPMTests project.yml
```

Expected: tests and build pass; `project.yml` and tests remain unchanged.

**Implementation Guidance:**

- This is a mechanical ownership checkpoint, not the final type-depth fix.
- Preserve caller/test-visible access and all private mutable runtime state. Do not widen anything beyond the explicit construction and stateless-policy seams above.
- Move the complete runtime-only tmux helper chain together rather than widening it.
- Move `TerminalCloseReason.isUserConfirmed` beside the runtime and retain fileprivate ownership.
- Keep shared launch policy in `RuntimeLaunchBootstrap`; Tasks 11 and 12 will absorb the temporary browser and terminal-tool seams into their final owners.

**Allowed Freedom:**

- Move tightly coupled private helper types into the same new file.

**Do Not Change:**

- Runtime behavior, signatures, ordering, tests, project configuration, or lint policy.

**Replan If:**

- The move requires widening private mutable runtime state, changing an initializer or method signature, duplicating policy, or exposing any additional cross-file seam.

## Task 6: Establish Real Ordered Launch Composition and Extract Terminal/Files Composition

**Goal:** Keep the exact `RuntimeLaunchBootstrap.runtime(...)` facade while moving the substantive ordered launch implementation physically under `Ibudo/RuntimeComposition`. Terminal and files construction move behind their owning modules. Git/browser, action/persistence/local-control, and restore/focus code may be mechanically staged under explicitly temporary modules, but their final ownership remains in Tasks 7–9.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  - Retain the exact facade, facade-only defaults, and shared runtime nvim/dispatch policy.
  - Do not retain an extension implementing `RuntimeLaunchComposition`.
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Create or complete: `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`
- Create or complete: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Create or complete: `Ibudo/RuntimeComposition/FilesRuntimeComposition.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchReferences.swift`
- Create during staging, then consume into the final `Ibudo/RuntimeComposition/RuntimeLaunchFoundationComposition.swift`: `Ibudo/RuntimeComposition/RuntimeLaunchFoundationStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchFeatureStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchFileActionStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchActionHandlerStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchRegistryStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchRestoreStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchPersistenceStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchLocalControlStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchFilePreviewSupportStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchCommandPaletteStaging.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeLaunchFocusStaging.swift`

**Contract Delta:**

- The exact external `RuntimeLaunchBootstrap.runtime(...)` signature and call-site default evaluation remain unchanged.
- `RuntimeLaunchComposition.runtime(inputs:)` is substantive, physically resides under `Ibudo/RuntimeComposition`, and explicitly preserves foundation → terminal/files base → Git → files search/watch → browser → handlers → registry → persistence → workspace/routing → restore → focus/palette → finalization order.
- The startup span `do`/`catch` and restore cleanup `defer` remain lexical to the top-level composition call and become active at the same points.
- Workspace, runtime, persistence, palette-controller, and local-control endpoint references remain separate and preserve their original strong/weak semantics and assignment points.
- `TerminalRuntimeBootstrap` owns terminal registry, cwd resolution, environment, metadata prerequisites, exit binding, and terminal preparation dependencies.
- `FilesRuntimeComposition` owns file preview, tree, search, watcher, and related activity/trace wiring.
- Temporary staging modules own implementation locality, not final feature interfaces. They pass concrete phase products only to immediately dependent phases rather than one god context or closure bag.
- After Tasks 7–9 consume temporary feature phases, no `Staging` file, type, or reference remains. `RuntimeLaunchFoundationComposition` owns only cross-cutting foundation/storage/reference construction; terminal and files phase products are constructed behind `TerminalRuntimeBootstrap` and `FilesRuntimeComposition` rather than a combined cross-feature staging assembly.
- Feature construction returns named assembly values rather than broad tuples.
- No deferred task, watcher, refresh, terminal preparation, browser restore request, local-control endpoint, focus hook, or initial reconciliation begins earlier.
- No assembly receives `IbudoRuntime` as a construction input or creates a cross-feature cycle.
- No public interface, protocol, test seam, target, lint suppression, or compatibility shim is added.

**Temporary Internal Seams:**

- `RuntimeLaunchBootstrap.openFileInRegisteredNvim`
- `RuntimeLaunchBootstrap.openFilePreviewFromRegisteredNvim`

These two methods may become internal because moving their large shared policy bodies would prematurely perform Task 12. No other bootstrap helper may widen merely to support staging.

**Required Evidence:**

```sh
just generate
just component-test
just session-persistence-sqlite-inspection-test
just session-restore-sqlite-inspection-test
just build-debug-app
git diff --name-only -- IbudoTests SwiftPMTests project.yml .swiftlint.yml
git diff --check
rg -n 'extension RuntimeLaunchComposition' Ibudo/RuntimeLaunchBootstrap.swift
```

Expected: the component suite, inspection tests, and build pass; scoped diffs and the `rg` result are empty.

Also run SwiftLint as structured JSON. Every file under `Ibudo/RuntimeComposition` must have zero findings, and `RuntimeLaunchBootstrap.swift` must have no `cyclomatic_complexity` finding. Run `git diff --no-index --check /dev/null <file>` for every new staging file.

Before final verification, prove `rg -n 'Staging' Ibudo/RuntimeComposition` is empty.

**Implementation Guidance:**

- Keep `RuntimeLaunchComposition` responsible for visible ordering, startup span handling, restore cleanup, runtime construction, late-binding assignment, and final scheduling.
- Use cohesive phase assemblies for foundation, feature staging, file actions, action handlers, registry, persistence/routing, restore, command palette, and focus.
- Reuse the existing terminal/files extraction unchanged where already correct.
- Move private launch-only helper implementations with their staging phase instead of widening them on `RuntimeLaunchBootstrap`.
- Local-control endpoint/mutation helpers belong in `RuntimeLaunchLocalControlStaging`; file-preview result/chooser completion helpers belong in `RuntimeLaunchFilePreviewSupportStaging`; restore-record helpers and command-palette construction helpers deepen their existing staging owners.
- Preserve capture lists and late-bound closures exactly.

**Do Not Change:**

- External runtime facade, terminal/file behavior, Git/browser behavior, action policy, restore/focus behavior, trace/activity content, tests, project configuration, or lint policy.
- Do not create the final Task 7–9 feature modules in this task.
- Do not use an empty marker, pass-through back to a facade-file implementation, one god context, or lint suppression.

**Replan If:**

- Real physical staging requires any bootstrap access widening beyond the two named nvim methods, changes the lexical restore cleanup lifetime, or cannot keep every `RuntimeComposition` file lint-clean.

## Task 7: Extract Git and Browser Composition

**Goal:** Move Git and browser construction and wiring behind feature-owned composition modules.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Delete after consumption: `Ibudo/RuntimeComposition/RuntimeLaunchFeatureStaging.swift`
- Modify only to consume the final browser assembly and shed browser-owned state/policy:
  - `Ibudo/RuntimeComposition/RuntimeLaunchActionHandlerStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchFocusStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchRestoreStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchPersistenceStaging.swift`
- Create: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Create: `Ibudo/RuntimeComposition/BrowserRuntimeComposition.swift`
- Discovery dependencies: existing Git repository modules and browser runtime store/bridge; modify only if their interface blocks the approved seam.

**Contract Delta:**

- Git repository store, queue, refresh, mutation, focused-repo, activity, and trace wiring move together.
- Browser runtime store, pane bridge, external opener, restore requests, focus suppression, and retry scheduling move together.
- Pending browser WebView focus state moves from persistence staging into the browser assembly; persistence staging no longer creates or owns it.
- The temporary `RuntimeLaunchFeatureStaging` implementation is fully consumed and deleted; no pass-through wrapper remains.
- Injected Git and browser test adapters retain precedence over production defaults.
- Browser profile, focus, restore, and navigation behavior remain unchanged.
- No feature-specific action registry is introduced.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just build-debug-app
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused tests and build pass; test diff is empty; new files are lint-clean.

**Implementation Guidance:**

- Return named assemblies containing only dependencies consumed by later composition.
- Keep repo state ownership in existing Git modules and browser state ownership in `BrowserRuntimeStore`.

**Allowed Freedom:**

- Keep small app-specific adapters beside the composition module when moving them into feature targets would invert dependencies.

**Do Not Change:**

- Git semantics, browser semantics, action IDs, profile policy, test adapters, or tests.

**Replan If:**

- Extraction requires a new Swift target dependency or makes an existing feature-neutral target depend on `Ibudo`.

## Task 8: Extract Central Actions and Persistence/Local-Control Composition

**Goal:** Move central action construction and persistence/local-control wiring out of the launch body while preserving single-registry ownership and late-bound runtime providers.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Modify only to retarget default shell-action construction from the deleted command-palette staging owner: `Ibudo/RuntimeComposition/RuntimeLaunchFoundationComposition.swift`
- Modify as needed to preserve the separate late-bound reference semantics: `Ibudo/RuntimeComposition/RuntimeLaunchReferences.swift`
- Consume and delete with no marker/pass-through remnants:
  - `Ibudo/RuntimeComposition/RuntimeLaunchRegistryStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchPersistenceStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchLocalControlStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchActionHandlerStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchFileActionStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchFilePreviewSupportStaging.swift`
  - `Ibudo/RuntimeComposition/RuntimeLaunchCommandPaletteStaging.swift`
- Create only when needed to keep command-routing ownership physically focused and lint-clean:
  - `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Actions.swift`
  - `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+FileActions.swift`
  - `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+CommandPalette.swift`
  - `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
  - `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+FilePreviewActions.swift`
  - `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+FileTreeActions.swift`
- Create: `Ibudo/RuntimeComposition/RuntimePersistenceComposition.swift`
- Create only when needed to keep persistence binding construction focused: `Ibudo/RuntimeComposition/RuntimePersistenceComposition+Bindings.swift`

**Contract Delta:**

- `CommandRoutingLaunchBootstrap` constructs the one `ActionRegistry`, handlers, dispatcher, confirmation behavior, observer hooks, and command runtime.
- `RuntimePersistenceComposition` owns session persistence construction, terminal-exit routing, composed mutation/dispatch observers, local-control lifecycle, and nvim/tmux provider bridges.
- `runtimeBox` and coordinator boxes remain late-bound; no provider closure executes before runtime assignment.
- Restore-mode cleanup, persistence scheduling, and dispatch suppression behavior remain unchanged.
- Action IDs, availability, side-effect flags, activity events, and traces remain unchanged.
- The temporary action, registry, command-palette, persistence, and local-control staging modules are fully consumed. Any support file extends or directly supports `CommandRoutingLaunchBootstrap`; no `RuntimeLaunch*Staging` pass-through remains for these responsibilities.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionPersistenceCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just session-persistence-sqlite-inspection-test
just build-debug-app
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused and SQLite inspection tests pass; build passes; test diff is empty; new file is lint-clean.

**Implementation Guidance:**

- Preserve ADR 05's central action ownership.
- Use named assembly values with explicit dependencies.
- Keep local-control startup failure and cleanup behavior unchanged.
- Keep the central action registry construction visibly owned by `CommandRoutingLaunchBootstrap`, even when its implementation is split across focused extension files.
- Use named focused builders/functions for registry handler groups, file preview/tree/search actions, and persistence metadata/observer/exit bindings; do not hide hundreds of launch statements inside computed-property getters.

**Allowed Freedom:**

- Decide whether command usage and snippet loading belong in central launch composition or persistence composition based on their current lifecycle, provided behavior and ownership remain unchanged.

**Do Not Change:**

- Action contracts, control protocol, persistence schema, diagnostic codes, traces, tests, or database records.

**Replan If:**

- The extraction duplicates an action registry, changes local-control authority, or alters persisted-state timing.

## Task 9: Extract Restore Application and Focus Composition

**Goal:** Move restore application and focus setup behind their ADR-aligned modules and reduce `RuntimeLaunchBootstrap.runtime(...)` below the selected complexity/body thresholds.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/RuntimeComposition/AppShellRestorer.swift`
- Create: `Ibudo/RuntimeComposition/RuntimeFocusComposition.swift`

**Contract Delta:**

- `SessionRestorePlanner` remains the planner and is unchanged.
- `AppShellRestorer` applies workspace, tab, pane, layout, terminal/browser preparation, warnings, traces, and startup-row preservation.
- `RuntimeFocusComposition` constructs the focus coordinator and installs existing hooks in baseline order.
- Restore `defer` cleanup remains effective on every exit path.
- `RuntimeLaunchBootstrap.runtime(...)` becomes a small facade/orchestrator and no longer violates `cyclomatic_complexity` or `function_body_length`.
- The `RuntimeLaunchBootstrap` type no longer violates `type_body_length`; runtime-composition files remain under file-length thresholds.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just session-restore-sqlite-inspection-test
just build-debug-app
swiftlint lint --no-cache Ibudo/RuntimeLaunchBootstrap.swift Ibudo/RuntimeComposition
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: focused and SQLite inspection tests pass; build passes; selected launch/type/file findings are absent; test diff is empty.

**Implementation Guidance:**

- Preserve startup order explicitly in `RuntimeLaunchComposition`.
- Keep restore application separate from config/database bootstrap.
- This task warrants Computer Use if automated evidence cannot prove restored focus and browser/address-field focus behavior.

**Allowed Freedom:**

- Split restore tracing helpers into a private support file if the result is a cohesive implementation rather than line-count displacement.

**Do Not Change:**

- Restore plan interpretation, persisted records, warnings, trace serialization, focus behavior, tests, or `IbudoApp`.

**Replan If:**

- The extraction would implement startup readiness/recovery or require behavior changes from `hardening.01`.

## Task 10: Deepen Workspace/Pane and Session Runtime Ownership

**Goal:** Move workspace/pane and session-lifecycle behavior with the state it mutates, while keeping the `IbudoRuntime` interface stable.

**Files / Ownership:**

- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Create: `Ibudo/Runtime/WorkspacePaneRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/SessionLifecycleRuntimeCoordinator.swift`

**Contract Delta:**

- Workspace create/select/rename/delete, pane ownership, terminal close routing, selected-workspace activation, session mutation recording, and termination cleanup delegate to state-owning modules.
- Workspace deletion confirmation state moves with workspace deletion behavior.
- Existing `IbudoRuntime` methods remain as stable forwarding interfaces where callers/tests use them.
- No broad mutable state becomes `internal`.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionPersistenceCoordinatorTests
just build-debug-app
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: tests and build pass; test diff is empty; new files are lint-clean.

**Implementation Guidance:**

- Move state and behavior together.
- Forwarding methods are acceptable at the stable `IbudoRuntime` interface; chains of pass-through internal modules are not.

**Allowed Freedom:**

- Combine workspace and session state in one module only if their lifecycle invariants cannot be separated without a wider interface.

**Do Not Change:**

- Workspace/pane behavior, confirmation semantics, exit behavior, persistence timing, or tests.

**Replan If:**

- The coordinator needs unrelated browser, Git, or tool-context state to perform its work.

## Task 11: Deepen Files, Git, and Browser Runtime Ownership

**Goal:** Move file, Git, and browser runtime behavior into cohesive state-owning modules while preserving `IbudoRuntime` forwarding interfaces.

**Files / Ownership:**

- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Create: `Ibudo/Runtime/FilesRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Create: `Ibudo/Runtime/BrowserRuntimeCoordinator.swift`

**Contract Delta:**

- File preview/tree/watch reconciliation state moves with reconciliation behavior.
- Git changes-pane capture and focused-repository reconciliation move with Git state.
- Browser reconciliation, rendering, navigation, failure tracing, and pending WebView focus move with browser state.
- Existing runtime methods and observable scheduling semantics remain unchanged.
- The modules own their tasks/flags rather than exposing mutable state to `IbudoRuntime`.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just build-debug-app
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: tests and build pass; test diff is empty; new files are lint-clean.

**Implementation Guidance:**

- Preserve task coalescing, cancellation, stale-result checks, and trace ordering.
- This task warrants Computer Use if browser or file-preview behavior is not fully proven by focused tests.

**Allowed Freedom:**

- Keep shared file watch coordination in the files module rather than duplicating it across preview/tree/search.

**Do Not Change:**

- Rendering, navigation, Git mutation, capture semantics, file-watch behavior, traces, or tests.

**Replan If:**

- A module needs another feature module's private mutable state instead of a narrow immutable context or callback.

## Task 12: Deepen Terminal and Tool-Context Runtime Ownership

**Goal:** Move terminal metadata, tmux/nvim context, tool navigation, and cwd-sensitive preflight behavior into a state-owning module and bring `IbudoRuntime` below the type-body threshold.

**Files / Ownership:**

- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Modify when consuming the discovered temporary Nvim seams: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/Runtime/TerminalToolRuntimeCoordinator.swift`
- Discovery: tightly coupled private tmux/navigation helper types currently adjacent to `RuntimeLaunchBootstrap` or `IbudoRuntime`.

**Contract Delta:**

- Terminal context provider state, tmux identity, refresh tasks, selection tasks, cwd-sensitive work counters, nvim routing, and tool-pane navigation move with their behavior.
- Existing `IbudoRuntime` methods remain stable forwarding interfaces where callers/tests depend on them.
- Provider freshness, cancellation, navigation ordering, visible-pane matching, diagnostics, and wait semantics remain unchanged.
- `IbudoRuntime` no longer violates `type_body_length`.
- Resulting runtime files do not violate `file_length`.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just build-debug-app
swiftlint lint --no-cache Ibudo/Runtime
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected: tests and build pass; selected type/file findings are absent; test diff is empty; new files are lint-clean.

**Implementation Guidance:**

- Preserve main-actor isolation and detached command execution.
- Move tmux/nvim helper types with the coordinator when they are implementation details.
- Encapsulate mutable provider/task/waiter state behind focused owner APIs; support-file extensions must not gain module-wide mutation access merely to split the implementation across files.
- Replace whole-runtime back-references with narrow named collaborators or callbacks, and consume temporary launch-layer Nvim routing seams in the terminal/tool owner.
- Coordinator construction and factories accept named dependencies/callbacks, never an `IbudoRuntime` value. Initialize the coordinator as a non-optional stored dependency; when a live-runtime callback cannot exist until initialization completes, use a dedicated weak late reference assigned at the end of initialization rather than an IUO coordinator.
- Format runtime files normally and leave structural headroom below lint thresholds; do not satisfy file length by compressing declarations or braces.
- Keep local-control protocol and authority in existing local-control modules.

**Allowed Freedom:**

- Split tmux and nvim internals into private support files if each file has cohesive ownership and no widened mutable interface.

**Do Not Change:**

- Tool commands, context freshness, trust policy, navigation behavior, diagnostic codes, control protocol, or tests.

**Replan If:**

- The extraction requires a new public protocol, changes provider freshness semantics, or moves local-control authority into the tool coordinator.

## Final Verification

After all tasks and per-task reviews are complete:

### Generate, test, and build

```sh
just generate
just unit-test
just component-test
just integration-test
just swiftpm-test
just session-restore-sqlite-inspection-test
just session-persistence-sqlite-inspection-test
just build-debug-app
```

Expected: all commands pass.

### Verify the untouched test oracle and repository scope

```sh
git diff --name-only -- IbudoTests SwiftPMTests
git diff --name-only -- project.yml .swiftlint.yml Ibudo/IbudoApp.swift
git diff --check
```

Expected: empty output for both scoped name checks and whitespace validation.

For every untracked file reported by `git status --short`, also run:

```sh
git diff --no-index --check /dev/null <untracked-file>
```

Empty output is the whitespace success condition; the nonzero `--no-index`
status only indicates that the file differs from `/dev/null`.

### Verify selected lint acceptance

Run `just lint` to record the remaining inventory. A nonzero exit caused only by unchanged out-of-scope debt is expected.

Run a structured SwiftLint report and confirm:

- no `large_tuple` finding in `FocusTransitionCoordinator.swift` or `GitPanelModels.swift`;
- no `notification_center_detachment` finding in `FilePreviewTextView.swift`;
- no `function_body_length` or `cyclomatic_complexity` finding for file-search rebuild execution;
- no `function_body_length` or `cyclomatic_complexity` finding for `RuntimeLaunchBootstrap.runtime(...)`;
- no `type_body_length` finding for `RuntimeLaunchBootstrap` or `IbudoRuntime`;
- no `file_length` finding in new runtime-composition/runtime files;
- no violation in any new production file;
- no new violation outside the selected baseline.

### Runtime and trace evidence

- Use Computer Use only where the implemented tasks leave material launch, restore, focus, browser, or runtime behavior that automated evidence does not fully prove.
- Compare `IbudoDebug` against the running production `Ibudo` baseline without modifying the baseline app.
- Inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` for applicable startup, restore, focus, browser, action, and file-search events.
- Confirm trace names, diagnostic codes, statuses, and parent relationships used by the changed paths remain compatible.
- Do not claim user manual UI signoff.

### Final review

Dispatch one fresh whole-implementation reviewer after all verification. It must confirm:

- specification coverage;
- no out-of-scope changes;
- unchanged test oracle;
- stable runtime facade;
- preserved ADR 05, ADR 21, and ADR 23 contracts;
- no unresolved per-task specification or quality findings;
- no commits or publication actions occurred.
