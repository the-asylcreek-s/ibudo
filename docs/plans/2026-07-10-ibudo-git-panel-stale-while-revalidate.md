# Ibudo Git Panel Stale-While-Revalidate Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Keep repository-scoped Git panel content visible after its first successful load while working-tree, History, and stash data revalidate independently across refreshes and cwd changes.

**Architecture:** Preserve the existing dependency direction: `IbudoServices` owns repository-root caching and Git reads, the per-tab Git runtime selects cached repository sessions and rejects stale work, and `IbudoAppShell` projects stable state into SwiftUI. Keep `GitRepositorySnapshot` as the compatibility projection while adding slice-level freshness and outcomes, then make the focused runtime consume the repository cache instead of publishing an empty snapshot during every retarget.

**Tech Stack:** Swift 6, Observation, SwiftUI, Swift Testing, XCTest, SwiftPM, Xcode component tests, XcodeGen.

**Source Spec:** `docs/specs/2026-07-10-ibudo-git-panel-stale-while-revalidate-design.md`

---

## Repo Reconciliation

- `GitRepositoryStore` already canonicalizes repository roots, retains models by root, tracks refresh generations, preserves a last-known-good snapshot after ordinary read failures, and rejects stale completions.
- `GitRepositoryRefreshService.refresh` currently reads status, History, and stash sequentially and completes one all-or-nothing snapshot refresh.
- `GitFocusedRepoRuntimeModel.retargetAndResolve` currently publishes `.resolving`, creates a resolved context with `snapshot: nil`, and then performs an automatic full refresh. It receives refresh results but has no repository-cache lookup dependency.
- `GitFocusedRepoRuntimeModel` already guards resolution, refresh, and mutation results with focus context generations and canonical repository roots. Those safety checks remain authoritative.
- The focused runtime currently stores one commit draft per workspace tab model. Repository switches clear it rather than retaining repository-scoped panel state.
- `GitPanelView` currently owns the selected Changes/History tab and folder expansion through private `@State`. It has no callback for History visibility and no repository-keyed selection, expansion, or scroll state.
- `GitPanelModel` currently derives one presentation from `GitFocusedRepoPanelState` plus mutation transients. It does not expose independent working-tree, History, or stash load states.
- `AppShellView`, `RightSidebarView`, `IbudoApp`, and `NativeWorkspaceTabWindowFactory` are the verified wiring seams for Git panel state and callbacks.
- Service coverage lives in `GitRepositoryStoreSwiftPMTests` and `GitRepositoryRefreshServiceSwiftPMTests`. Focused runtime and panel coverage live in `RuntimeLaunchBootstrapGitContextTests` and `GitPanelViewTests`, both included in the `IbudoComponentTests` scheme.
- No source membership change is expected. If a new source or test file is introduced, reconcile `Package.swift` or `project.yml` and run `just generate` as required.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Implement behavior test-first and keep each task passing before moving on.
- Run all Swift, SwiftPM, Xcode, XcodeGen, and `just` commands outside restricted execution.
- Use dot-style SwiftPM filters and treat a successful command that executes zero tests as failed evidence.
- Use `just focused-test` for Xcode checks so the shared DerivedData path, serial test execution, and `-enableCodeCoverage NO` remain intact.
- Run `just generate` only when project membership or generated project inputs change.
- Rebuild the debug app with `just build-debug-app` before handoff.
- Visual acceptance remains user-owned. Agent-owned evidence covers contracts, state transitions, action safety, focused tests, traces, and build output.

## File / Ownership Map

- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
  Owns repository-root cached values, per-slice freshness, generations, pending refreshes, failures, and merged compatibility snapshots.
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`
  Owns requested-slice Git reads and completion into the store.
- Modify if shared contracts are required: `IbudoCore/Git/GitContracts.swift`
  Owns stable cross-module refresh-slice identifiers or result contracts; keep service-only state in `IbudoServices` when possible.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift`
  Proves slice independence, retained values, stale-result rejection, and repository-root cache lookup.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`
  Proves that requested slices execute only their Git read families and merge safely.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
  Owns active repository-session selection, retarget generations, repository-scoped panel state, slice refresh policy, mutation invalidation, and focused traces.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
  Owns cache-lookup and slice-refresh dependency injection plus tab-scoped panel callbacks.
- Modify if the focused presentation contract needs new states: `IbudoCore/Git/GitFocusedRepoContracts.swift`
  Owns cross-module focused Git context and panel state without importing SwiftUI.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires the repository store lookup, slice refresher, action routing, and activity integration.
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
  Proves same-repository continuity, cached and uncached switches, lazy History, mutation safety, and trace attributes.
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
  Owns stable presentation mapping for cold load, revalidation, stale values, slice failures, and repository-scoped UI state.
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
  Owns mounted panel composition, refresh indicators, selection, expansion, scroll restoration, and History visibility notifications.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
  These four seams pass the active repository presentation state and callbacks between the runtime and panel without bypassing existing action routing.
- Test: `IbudoTests/GitPanelViewTests.swift`
  Proves model content retention, section-scoped loading and failure states, repository-scoped view state, and refresh requests.

## Explicit Non-Goals

- No file watching, polling, or filesystem-event refresh coordination.
- No diff rendering, hunk staging, line staging, or conflict-resolution editing.
- No fetch, pull, push, branch mutation, stash mutation, amend, PR, GitHub, or remote Git workflow.
- No generic stale-while-revalidate framework for other panels.
- No retargeting changes for captured Changes panes.
- No persistence of Git panel cache or UI state across app launches.
- No replacement of the existing per-repository mutation queue.

## Task 1: Slice-Aware Repository Cache And Refresh Reads

**Goal:** `GitRepositoryStore` retains independently refreshable working-tree, History, and stash values while continuing to expose a merged `GitRepositorySnapshot` to existing consumers.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`
- Modify only if a cross-module slice identifier is necessary: `IbudoCore/Git/GitContracts.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`

**Contract Delta:**

- Represent working tree, History, and stash as independently refreshable store slices keyed by canonical repository root.
- Each slice records its last successful value, `idle`/`loading`/`revalidating`/`failed` state, last-success time, latest error, refresh generation, and pending request identity.
- Preserve `GitRepositoryStoreModel.currentSnapshot` as a merged compatibility projection. Completing one slice replaces only that slice's fields and must not blank or freshen unrelated fields.
- Preserve the current confirmed-unavailable behavior for repository identity failures. A status read proving the repository unavailable may invalidate the active repository data, but History or stash failure must never mark the repository unavailable.
- A revalidation failure retains that slice's last successful value. A first-load failure records no successful value and exposes a slice-local failure.
- Allow refresh requests to name the required slices. The existing full-refresh call shape may remain as a compatibility wrapper with all slices selected until runtime callers migrate.
- Working-tree refresh executes only `git status`; History executes only `git log`; stash executes only `git stash list`.
- Multiple requested slices may execute sequentially or concurrently, but the working-tree result must be publishable without waiting for History or stash.
- Stale completion checks are per repository and per slice. An older History completion cannot overwrite newer History, and a newer working-tree request must not make an unrelated stash completion stale.
- Keep operation IDs, pending operations, diagnostics, canonical-root checks, and redacted command summaries intact.

**Required Evidence:**

1. Add failing Swift Testing cases proving:
   - a working-tree request leaves cached History and stash untouched;
   - a History failure retains working-tree freshness and cached History;
   - working-tree and History generations reject stale results independently;
   - a model lookup by canonical or symlinked root returns the same cached session;
   - requesting only working-tree data does not run History or stash commands;
   - requested multi-slice completion can expose working-tree success before slower History or stash work completes.
2. Run each suite and confirm the new cases fail for the missing slice-aware behavior:

   ```sh
   swift test --filter IbudoServicesSwiftPMTests.GitRepositoryStoreSwiftPMTests
   swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
   ```

3. Implement the store and service changes.
4. Rerun both commands and require non-zero executed test counts with no failures.

**Implementation Guidance:**

- Preferred shape; adapt names to current conventions: introduce a small `GitRepositoryRefreshSlice` identifier and explicit slice state rather than a generic application-wide resource abstraction.
- Build the merged snapshot from the latest successful value of each slice. Do not make `GitRepositorySnapshot` itself own request lifecycle state.
- Reuse the store clock and request-ID generator so freshness and stale-result tests remain deterministic.
- Preserve a compatibility full-refresh entry point until Tasks 2 and 3 migrate every runtime call site.

**Allowed Freedom:**

- Slice state may be expressed as explicit structs or a constrained internal generic when Codable, Sendable, and Equatable behavior remains clear.
- Requested slices may use a set, option set, or small request value.
- The service may publish one aggregate outcome or ordered slice outcomes if the runtime can observe working-tree completion independently.

**Do Not Change:**

- Git parser formats or working-tree bucket semantics.
- Git mutation commands or queueing.
- Repository-root canonicalization.
- Existing remote-Git refusal behavior.

**Replan If:**

- Keeping `currentSnapshot` as a compatibility projection would require weakening slice freshness or stale-result safety.
- Independent publishing requires a broad public API change outside Git service and focused-runtime consumers.

## Task 2: Cache-Backed Focused Retargeting

**Goal:** The per-tab focused runtime selects cached repository sessions after cwd resolution and never returns a previously loaded repository to cold loading during same-repository retargeting.

**Files / Ownership:**

- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify if required: `IbudoCore/Git/GitFocusedRepoContracts.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`

**Contract Delta:**

- Inject repository-cache lookup into the focused runtime alongside resolution and refresh dependencies.
- A cwd target change creates a new focus generation and disables Git mutations until the repository root is confirmed for that generation.
- Do not expose the previous repository as the confirmed action context while resolution is pending.
- After resolution:
  - same canonical root: update terminal provenance, retain the cached session, repository UI state, pending-safe content, and draft, then revalidate working-tree data;
  - cached different root: switch directly to that root's last successful merged snapshot, restore its repository UI state, then revalidate working-tree data;
  - uncached different root: publish a confirmed context with cold working-tree state while keeping the panel shell representable;
  - unavailable target: publish the existing structured unavailable reason without retaining runnable actions from the previous repository.
- Automatic retarget refresh requests only the working-tree slice.
- Continue rejecting stale resolver, cache-lookup, slice-refresh, and mutation results using open-model, workspace-tab, focus-generation, canonical-root, and slice-generation checks.
- Repository-specific transient state is keyed by canonical root within the per-tab runtime model. At minimum it owns commit draft, selected Changes/History tab, selected path, expanded node IDs, and a restorable scroll anchor.
- A repository's draft and view state never appear in another repository. Returning to a cached repository restores them for the current app session.
- Existing `ActionContextSnapshot.repo`, captured Changes-pane behavior, mutation pending state, and workspace-tab isolation remain intact.

**Required Evidence:**

1. Add failing XCTest coverage for:
   - a cwd change between two directories in one repository retaining snapshot and draft while a working-tree revalidation is pending;
   - a cached cross-repository switch publishing the target cache immediately after root confirmation;
   - an uncached cross-repository switch never attaching the old snapshot to the new root;
   - mutation requests being unavailable while retarget resolution is unconfirmed;
   - stale resolution and cache results not replacing a newer target;
   - returning to a repository restoring only that repository's draft and presentation state;
   - automatic retarget requesting working-tree but not History or stash;
   - workspace tabs retaining independent focused caches and presentation state.
2. Run and confirm the new cases fail before implementation:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
   ```

3. Implement the cache lookup, retarget state, repository-scoped transients, and bootstrap wiring.
4. Rerun the focused test and require all selected tests to pass with code coverage disabled by the recipe.

**Implementation Guidance:**

- Preferred shape; adapt to existing enums: represent pending retarget separately from confirmed action context so the panel can retain a stable shell without treating old repository data as actionable.
- Cache selection occurs only after resolver confirmation of the canonical root. Do not infer same-repository identity from cwd path prefixes.
- Replace the single `commitDraft` storage with repository-keyed state while preserving the current public update path through `GitFocusedRepoRuntimeStore`.
- Keep cached data in `GitRepositoryStore`; the focused runtime should hold selection and repository-scoped UI transients, not duplicate service cache ownership.

**Allowed Freedom:**

- The focused state may gain a retargeting presentation case or expose retarget metadata alongside the existing enum, provided action-context derivation cannot see the previous repository as confirmed.
- The repository-scoped transient value may live in `Ibudo/Git` unless a non-SwiftUI contract is needed across modules.

**Do Not Change:**

- Selected-tab focused-repository policy.
- Remote terminal unavailability behavior.
- Captured Changes-pane identity or restoration.
- Mutation command semantics.

**Replan If:**

- The resolver cannot safely identify same-repository cwd changes without another external process read.
- Preserving stable presentation would require exposing stale repository data through `ActionContextSnapshot.repo` during unresolved retargeting.

## Task 3: Slice Refresh Policy, Mutation Invalidation, And Diagnostics

**Goal:** The focused runtime refreshes only the slices required by the active interaction and emits enough evidence to distinguish cold load, revalidation, cache selection, failures, and stale-result rejection.

**Files / Ownership:**

- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify if service outcome metadata needs refinement: `IbudoServices/Git/GitRepositoryStore.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
- Test if store traces change: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift`

**Contract Delta:**

- Manual Refresh always requests working-tree data.
- Manual Refresh also requests History and stash when the repository-scoped selected tab is History.
- Selecting History requests only stale, failed, invalidated, or never-loaded History and stash slices. Reopening History while both slices are fresh performs no reads.
- Stage, unstage, Stage All, and Unstage All success revalidate only working-tree data.
- Commit success clears the active repository draft, revalidates working-tree data, and invalidates History.
- If History is visible when commit succeeds, revalidate History immediately. Otherwise refresh it on the next History selection.
- Commit and staging operations do not invalidate stash.
- A slice revalidation failure retains its cached value and records failure only for that slice. Manual failure keeps the existing inline/activity feedback contract; automatic failure is traceable without producing an unrelated whole-panel error.
- Emit or enrich trace evidence with bounded attributes for refresh slice, cold-load versus revalidation, cache hit versus miss, same-root versus root-switch retarget, retained stale data, focus generation, slice generation, and stale-result reason.
- Preserve path redaction, bounded file paths, current activity event ownership, and non-secret command summaries.

**Required Evidence:**

1. Add failing runtime tests proving:
   - opening History with stale cached data requests History and stash without clearing either;
   - opening fresh History performs no refresh;
   - manual refresh from Changes requests only working tree;
   - manual refresh from History requests all three slices;
   - stage and unstage success refresh only working tree;
   - commit success clears only the active repository draft and invalidates History;
   - visible History revalidates immediately after commit while hidden History waits;
   - History failure does not alter working-tree freshness or action availability;
   - stale slice results produce the expected bounded slice and generation trace attributes.
2. Run the focused runtime suite and confirm the new assertions fail before implementation:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
   ```

3. Implement refresh policy, invalidation, failure mapping, traces, and activity behavior.
4. Rerun the runtime suite. If store tracing changed, also run:

   ```sh
   swift test --filter IbudoServicesSwiftPMTests.GitRepositoryStoreSwiftPMTests
   ```

5. Require non-zero selected test counts and no failures.

**Implementation Guidance:**

- Centralize refresh decisions in the focused runtime. The view reports tab selection; it does not call Git services directly.
- Treat invalidation as freshness state, not deletion of cached values.
- Keep diagnostics per slice so one failure cannot overwrite another slice's failure or success timestamp.

**Allowed Freedom:**

- History and stash may share one History-tab trigger while retaining independent cache and failure state.
- Trace event names may extend existing `git.sidebar.*` names or introduce focused names consistent with current diagnostics conventions.

**Do Not Change:**

- Activity-center schemas unrelated to Git refresh failures.
- Mutation success/failure wording except where slice-specific recovery requires clarification.
- Refresh freshness threshold defaults unless tests prove the existing threshold cannot be reused per slice.

**Replan If:**

- Current action dispatch cannot read the selected Git tab without introducing a cross-layer dependency; add a narrow runtime callback rather than placing UI state into `ActionContextSnapshot`.
- Slice diagnostics would expose raw command output or unbounded paths.

## Task 4: Stable Panel Projection And Repository-Scoped Interaction State

**Goal:** The right-sidebar Git panel remains mounted, renders cached content during revalidation, scopes loading and failures to affected regions, and restores repository-specific interaction state.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Test: `IbudoTests/GitPanelViewTests.swift`
- Test integration callbacks as needed: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`

**Contract Delta:**

- Project focused runtime data into independent identity, working-tree, History, and stash presentation states.
- Distinguish cold loading from revalidation. A slice with cached content continues rendering that content while revalidating.
- Keep panel container, header structure, tabs, action row, and commit-box structure mounted during refresh and retarget transitions.
- Repository-dependent header fields and content may show cold loading only when the confirmed target has no successful cached values.
- While target resolution is unconfirmed, keep mutation controls visible but disabled and do not label the previous repository's content as the new repository.
- Animate or otherwise subtly indicate active working-tree revalidation on the existing Refresh control without replacing the header.
- Show working-tree failures in Changes, History failures beside History, and stash failures beside stash content. A failure with cached data shows stale content plus compact retry guidance.
- Move selected tab, selected path, expanded section/folder IDs, and scroll anchor from private unkeyed view state into the runtime-backed repository-scoped presentation state.
- Reconcile file rows by repository-relative path. Preserve selection and expansion for surviving paths; remove state for paths no longer present.
- Notify the focused runtime when History becomes selected. The panel must not invoke service objects directly.
- Preserve existing Open Changes, stage/unstage, bulk actions, commit behavior, passive PR seam, theme tokens, and approximately 400-point layout.

**Required Evidence:**

1. Add failing panel tests proving:
   - revalidating working-tree content remains in `visibleText` and runnable actions remain correctly gated;
   - cold loading is limited to repository-dependent presentation;
   - working-tree, History, and stash failures map to their owning regions;
   - the Refresh control reports revalidation without replacing cached content;
   - selecting History emits one runtime callback and does not retarget the repository;
   - repository A and repository B retain independent tab, draft, selection, expansion, and scroll-anchor state;
   - returning to repository A restores surviving row state and removes entries for deleted paths;
   - unresolved retarget state exposes no mutation request for the previous repository.
2. Run and confirm the new cases fail before implementation:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
   ```

3. Implement the model, view, and app-shell callback wiring.
4. Rerun the panel suite and the focused runtime suite:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
   ```

5. Require both selectors to execute tests and pass with code coverage disabled by the recipe.

**Implementation Guidance:**

- Preferred shape; adapt to current SwiftUI capabilities: pass a small runtime-backed Git presentation state plus update callbacks into `GitPanelView`, similar to existing panel state bindings, without importing SwiftUI into `IbudoCore` or the runtime.
- Use stable repository-root and relative-path identities. Avoid `.id` changes on the whole panel that force SwiftUI reconstruction.
- A scroll anchor may use the top visible repository-relative path rather than a raw pixel offset if that yields deterministic restoration.
- Retain the existing panel model as the pure presentation-test seam; do not move Git rules into view bodies.

**Allowed Freedom:**

- Selection may remain visually subtle if the existing design has no strong selected-row treatment, but its stable identity and restoration must be testable.
- Expansion cleanup may occur during model projection or runtime reconciliation.
- Revalidation indication may use rotation, progress style, or equivalent theme-consistent feedback.

**Do Not Change:**

- The approved Git panel layout or semantic buckets.
- Captured Changes-pane behavior.
- File action payload validation.
- Theme or typography system.
- User-owned visual acceptance boundary.

**Replan If:**

- Reliable scroll restoration requires AppKit bridging or introduces unstable layout behavior. Preserve stable content first and document the narrowest alternate anchor strategy before proceeding.
- Runtime-backed presentation state creates a dependency from runtime modules into SwiftUI.

## Task 5: Integrated Regression And Scope Verification

**Goal:** Prove the complete stale-while-revalidate flow without broadening the Git panel task.

**Files / Ownership:**

- Modify only for confirmed regressions: files already owned by Tasks 1-4.
- Inspect: `Package.swift`, `project.yml`, and generated project state only if source membership changed.
- Inspect: approved spec and implementation diff for acceptance coverage and excluded workflows.

**Contract Delta:**

- No new behavior. This task verifies the integrated service, focused runtime, panel, diagnostics, and build boundary.
- Keep UI acceptance user-owned. Do not claim manual visual validation.

**Required Evidence:**

1. Run the service suites and require non-zero test counts with no failures:

   ```sh
   swift test --filter IbudoServicesSwiftPMTests.GitRepositoryStoreSwiftPMTests
   swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
   ```

2. Run the focused Xcode suites:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
   just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
   ```

3. If source or test membership changed, run `just generate`, inspect the generated diff, and confirm only intended membership changes.
4. Build the debug app:

   ```sh
   just build-debug-app
   ```

5. Run artifact and scope checks:

   ```sh
   git diff --check
   git status --short
   ```

6. Inspect the production diff under `IbudoCore/Git`, `IbudoServices/Git`, `Ibudo/Git`, `Ibudo/RuntimeLaunchBootstrap.swift`, `IbudoAppShell/Git`, and the four app-shell wiring files. Confirm it introduces no watcher/polling loop, remote Git, fetch/pull/push, branch mutation, stash mutation, diff rendering, hunk staging, or captured Changes-pane retargeting.
7. Confirm trace evidence distinguishes cache hit/miss, same-root/root-switch, refresh slice, cold load/revalidation, retained stale values, and stale-result rejection without raw command output or unbounded paths.

**Implementation Guidance:**

- Patch only failures caused by this task. Record unrelated failures separately without expanding scope.
- Preserve the last passing task checkpoint if integrated verification exposes an architectural contradiction.

**Allowed Freedom:**

- Combine SwiftPM filters in one invocation only if output still proves that both suites executed non-zero tests.

**Do Not Change:**

- Unrelated app-shell, terminal, file-preview, watcher, session, or command behavior.
- Git history beyond the explicit user-authorized commit workflow.

**Replan If:**

- Any acceptance criterion requires filesystem watching, remote operations, or captured Changes-pane retargeting.
- Focused tests reveal that slice-aware caching cannot preserve existing action-context safety.

## Final Verification Checklist

- [ ] First uncached repository load shows cold state only in repository-dependent regions.
- [ ] Ordinary refresh after a successful load keeps cached content visible.
- [ ] Same-repository cwd changes never return the panel to cold loading.
- [ ] Cached repository switches show the target cache immediately after root confirmation.
- [ ] Uncached repository switches never present the previous repository as the target.
- [ ] Working-tree refresh does not wait for History or stash.
- [ ] History and stash refresh lazily and preserve independent freshness and failures.
- [ ] Manual refresh requests slices according to the selected tab.
- [ ] Mutations are blocked during unconfirmed retargeting and retain existing pending/error behavior.
- [ ] Commit clears only the active repository draft after success and invalidates History.
- [ ] Repository-specific tab, draft, selection, expansion, and scroll-anchor state restores safely.
- [ ] Stale resolver, cache, refresh, and mutation results cannot overwrite newer context.
- [ ] Slice failures retain last-known-good values and stay scoped to their owning presentation.
- [ ] Required trace attributes are present, bounded, and redacted.
- [ ] Focused SwiftPM and Xcode suites execute non-zero tests and pass.
- [ ] `just build-debug-app` succeeds.
- [ ] `git diff --check` is clean and no excluded workflow entered the production diff.
