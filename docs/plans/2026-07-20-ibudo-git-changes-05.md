# Ibudo Git Changes 05 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Complete the captured Changes-pane workflow with live combined, unstaged, and staged unified diffs, a web-rendered file rail, file stage/unstage, mutation-triggered refresh, and structured hunk rendering/navigation without hunk mutation.

**Architecture:** Native Swift contracts and repo-scoped services remain authoritative for captured pane identity, Git reads, file mutations, persistence, actions, and diagnostics. The existing pane-keyed `IbudoDiffRuntime` WebView remains the only renderer host; its Svelte surface composes a pinned vanilla `@pierre/trees` file rail beside the shipped vanilla `@pierre/diffs` `CodeView` and emits only validated typed file-rail intents.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, AppKit, WebKit, XCTest, Swift Testing, Git CLI, Svelte 5, TypeScript, Vite, Vitest, vanilla `@pierre/diffs` 1.2.12, vanilla `@pierre/trees` 1.0.0-beta.5, pnpm through `mise`

**Source Spec:** `docs/specs/2026-07-20-ibudo-git-changes-05-design.md`

---

## Repo Reconciliation

- Verified: `git-changes.03` and `git-changes.04` are complete; the amended catalog requires captured identity, non-retargeting, unified rendering when included, and file-level stage/unstage refresh.
- Verified: the current worktree contains the first contract slice, including same-repo/source-tab reuse and Bonsplit selected-file synchronization. It also contains hunk-mutation presentation and intent additions that must be removed under the approved revised scope before dependent tasks proceed.
- Verified: `ChangesPaneContext` captures canonical repo identity, source workspace/tab/pane provenance, selected file, combined mode, unified display mode, file-rail state, and renderer hints. Reuse identity is canonical repository plus source workspace/tab, while pane content ID remains the runtime owner.
- Verified: `GitRepositoryStore`, `GitRepositoryRefreshService`, `GitRepositoryMutationService`, and `GitOperationQueue` already provide last-known status, file mutation, pending-operation, and per-repo serialization seams. No hunk mutation service or patch-standard-input support is required.
- Verified: `DiffDocument` is source-neutral and the bridge validates pane/request/document/generation identity. The revised contracts need a Swift-owned file-rail snapshot, lane identity for rendering, file selection/filter/action intents, and no hunk mutation capability or authority.
- Verified: production diff composition still defaults to unavailable/disabled adapters unless tests inject alternatives. `DiffRuntimeCoordinator` owns one `DiffRendererRuntimeHandle` per pane content ID and already reconciles pane removal, termination, restore hints, visibility, focus, recovery, and WebView reuse.
- Verified: the shipped Svelte page owns one `PierreRendererAdapter` backed by vanilla `CodeView`; it has strict parsing, acknowledged incremental delivery, source indexing, copy/find/focus behavior, bounded workers, and deterministic bundle tooling. It has no Trees dependency.
- Verified: pinned `CodeView` 1.2.12 has no public hunk-header composition hook. The revised scope requires no such hook and prohibits hunk mutation controls.
- Verified: `Package.swift` automatically includes Swift sources and SwiftPM tests by directory. `project.yml` explicitly lists component/integration test files, so new Xcode tests require project membership plus `just generate`.
- Reconciled source modes: `workingTreeCombined` remains decode-compatible and is joined by `workingTree` and `staged`. Unified remains the only display mode.
- Reconciled refresh ownership: `.05` refreshes on load, restore, mode change, explicit refresh, and completed file mutation. Watchers, timers, polling, and refresh coalescing remain `.06` work.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Work on the current branch; do not create or switch worktrees or branches.
- Run every Swift, SwiftPM, XcodeGen, Xcode, SwiftLint, SwiftFormat, and wrapping `just` command outside the sandbox.
- Run every direct pnpm, pnpx, and Node command through `mise exec --`; `mise.toml` remains the sole Node/pnpm authority.
- Use `just focused-test` for Xcode checks so shared DerivedData, serial execution, and `-enableCodeCoverage NO` remain intact.
- Treat a focused selector that executes zero tests as failed evidence.
- Use SwiftPM for pure contracts, parsing, and Git services; use Xcode only for app composition, AppKit/WebKit, persistence hosting, and app-host behavior.
- After adding an Xcode test file or changing membership, update `project.yml` and run `just generate`.
- Normal Swift/Xcode builds consume committed `web/build/`; they must not install dependencies or rebuild the web project.
- Use `mktemp -d` plus cleanup traps for real temporary Git repos or bundle comparisons. Leave no large artifacts in `/private/tmp`.
- After any Swift change, run repository-wide `swiftlint lint --no-cache --only-rule file_length`; it must exit successfully with no error-level findings.
- Manual visual, interaction, keyboard, scrolling, and focus acceptance remains user-owned.

## File / Ownership Map

- Core contracts: `IbudoCore/Git/ChangesPaneContracts.swift`, `IbudoCore/Git/GitFocusedRepoContracts.swift`, `IbudoCore/Diff/DiffFileRailContracts.swift`, source-neutral lane/document contracts, bridge intent/schema/validator files, and their SwiftPM tests.
- Pane reuse: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+PaneCreation.swift`, `Ibudo/Runtime/GitRuntimeCoordinator.swift`, Bonsplit synchronization tests.
- Web rail: `IbudoWebAssets/DiffRenderer/web/` source, tests, package lock, production evidence scripts, and generated `build/`.
- Git acquisition: new `IbudoServices/Git/GitChangesDiffContracts.swift`, `GitChangesDiffService.swift`, `GitUnifiedPatchParser.swift`, and `GitUntrackedDiffLoader.swift` plus SwiftPM tests. These parse Git diff output for rendering only; they own no applyable hunk authority.
- Runtime and shell: Git/diff runtime composition, `ChangesPaneRuntimeModel`, coordinators, `ChangesPaneView`, passive native host integration, and component tests.
- Routing: Changes-pane command handlers, action catalog/registry, production renderer intent consumer, and command/runtime/bridge tests.
- Lifecycle: Changes pane restore, cancellation, cleanup, diagnostics, hosted tests, and `project.yml` membership.

## Explicit Non-Goals

- Do not add hunk Stage/Unstage, hunk mutation intents/capabilities, opaque hunk action IDs, patch provenance, fingerprints, `git apply`, stale-hunk validation, or hunk-specific pending/feedback state.
- Do not add split rendering or a split/unified control.
- Do not add line or selected-range staging.
- Do not add discard, restore, file deletion, hunk deletion, or destructive mutation.
- Do not add stage-all, unstage-all, commit, amend, or duplicate sidebar workflows.
- Do not add watchers, polling, timers, automatic focus refresh, or `.06` coordination.
- Do not add history, stash, branch/range, PR, GitHub, remote Git, review-pane acquisition, or composer chips.
- Do not make Trees, Pierre, Svelte, or JavaScript authoritative for paths, status, file-action eligibility, persistence, Git commands, or diagnostics.
- Do not use React entry points, add a second WebView/message channel, patch private Trees/Pierre DOM, or enable renderer network/filesystem access.
- Do not tune shipping-scale thresholds beyond existing `.04` budgets and request-local acquisition bounds.

## Task 1: Captured Pane, File-Rail, And Lane Contracts

**Goal:** Pure contracts encode captured intent, same-repo reuse, source lanes, file-rail presentation, and typed file-rail actions while removing all hunk mutation authority from the current worktree.

**Files / Ownership:**

- Modify: `IbudoCore/Git/ChangesPaneContracts.swift`
- Modify: `IbudoCore/Git/GitFocusedRepoContracts.swift`
- Modify: `IbudoCore/Diff/DiffFileRailContracts.swift`
- Delete or replace cohesively: `IbudoCore/Diff/DiffMutationPresentationContracts.swift`
- Modify/create a source-neutral lane contract file as required by cohesive ownership.
- Modify: `IbudoCore/Diff/DiffDocumentContracts.swift`
- Modify: `IbudoCore/Diff/DiffRendererIntentContracts.swift`
- Modify: `IbudoCore/Diff/DiffRendererBridgeContracts.swift` and existing raw schema/validators.
- Modify: `IbudoDiffRuntime/DiffRendererBridge.swift` only for exhaustive capability mapping after hunk intents are removed.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+PaneCreation.swift`
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Test: current Changes-pane, file-rail, document, bridge, store, and Bonsplit identity suites.

**Contract Delta:**

- Preserve decode compatibility for `working_tree_combined`; add `working_tree` and `staged` with presentation labels outside persistence.
- Keep unified as the only display mode.
- Persist validated rail collapsed/visible state and bounded filter text; keep expansion/focus/scroll as renderer hints.
- Reuse by canonical repository identity plus source workspace/tab. Exclude source pane, panel mode, selected file, source mode, display mode, rail state, and renderer hints.
- Preserve actual pane content ID as independent runtime/persistence owner.
- Keep immutable replacement helpers for selected file, source mode, rail state, and renderer hints.
- Carry repository-relative rail rows with status, staged state, counts, conflict, pending, stale/fallback presentation, and opaque file Stage/Unstage action IDs.
- Carry explicit staged/unstaged lane identity for render items and navigation without per-hunk action availability.
- Remove `stageHunk` and `unstageHunk` intents/capabilities and every opaque hunk action type added by the current worktree. Keep previous/next-hunk navigation. Keep versioned Discard/Comment future cases unavailable.
- Keep patch bytes, blob freshness IDs, absolute roots, Git argv, and content fingerprints out of Codable renderer values.
- Keep strict typed intents for selecting a repository-relative file, changing bounded rail filter state, and invoking a current opaque file action.
- Reject malformed paths, duplicate row/action IDs, unknown states, identity mismatches, stale file actions, invalid origins, and subframes before forwarding.
- In both store-only and Bonsplit paths, file-targeted open reuses one matching pane, updates store and live surface content, and preserves current mutable intent for no-file opens.

**Required Evidence:**

```sh
swift test --filter IbudoCoreSwiftPMTests.ChangesPaneContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.DiffFileRailContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.DiffDocumentContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.DiffRendererBridgeContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitChangesIdentityTests
```

- Tests execute nonzero counts and prove legacy decode, three source modes, stable identity exclusions, immutable capture, path/ID validation, render-lane identity without hunk action authority, strict origins/current file actions, disabled Discard/Comment, same-repo reuse, and live Bonsplit selected-file synchronization.

**Implementation Guidance:**

- Keep source-neutral renderer contracts in `IbudoCore/Diff`; Git acquisition remains in services.
- Prefer optional file rail on `DiffDocument` so `.04` fixtures remain compatible.
- Split only along cohesive ownership/file-length boundaries.

**Do Not Change:**

- Do not add Git reads, WebKit UI, SwiftUI, watcher state, or new module dependencies.
- Do not preserve dormant hunk Stage/Unstage authority for hypothetical future use.

**Replan If:**

- File-rail/lane contracts require Git service imports.
- Backward decoding requires an uncovered migration contract.

## Task 2: Vanilla Trees Public-API Gate

**Goal:** The existing Svelte bundle mounts one vanilla Trees rail beside Pierre, proves public APIs and deterministic cleanup in a real WKWebView, and retains local-only production packaging.

**Files / Ownership:**

- Modify: `IbudoWebAssets/DiffRenderer/web/package.json`, `pnpm-lock.yaml`
- Create/Test: `src/lib/trees-adapter.ts`, `src/lib/trees-adapter.test.ts`
- Create: `src/lib/FileRail.svelte`
- Modify: `src/lib/PierreRenderer.svelte`, `pierre-adapter.ts`, `renderer.ts`, `routes/+page.svelte`
- Modify/Test: current web fixtures, renderer/page tests, packaging scripts.
- Modify: `scripts/production-evidence-plugin.mjs`, `scripts/verify-bundle.mjs`
- Generated: `web/build/` only through the build recipe.
- Create/Test: `IbudoTests/DiffRendererTreesWebKitTests.swift`
- Modify: `project.yml`

**Contract Delta:**

- Add exact `@pierre/trees` 1.0.0-beta.5 from `web/` with `mise exec -- pnpm add --save-exact @pierre/trees@1.0.0-beta.5`.
- Import only the Trees vanilla root API; keep Pierre on vanilla `CodeView`; import no React entry point.
- Construct one Trees instance per renderer lifetime, update it through documented public path/status/selection/composition APIs, and call `cleanUp()` exactly once on release.
- Aggregate one row per repository-relative path even when combined mode has staged and unstaged render items.
- Keep single native selection. User Trees selection emits an origin-tagged typed intent; native selection focuses/scrolls Trees and Pierre without echo.
- Rail search/filter changes rail presentation only and uses the existing bridge. Full diff document and Pierre index remain intact.
- Render Swift-supplied partial, conflict, pending, stale, fallback, counts, and file-action availability through documented Trees composition/action APIs. Disable rename, move, drag/drop, and filesystem mutation.
- Render no hunk mutation controls. Retain CodeView hunk rendering, expansion, and navigation through existing public APIs.
- A Trees failure degrades the rail only, preserving Pierre and native navigation.
- Require exact Trees license/notice, Preact/runtime graph, reachable emitted assets, and absence of React/ReactDOM, external runtime fetches, undeclared assets, and non-vanilla entries.

**Required Evidence:**

```sh
just diff-renderer-check
just diff-renderer-test
just diff-renderer-build
just diff-renderer-verify
just generate
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererTreesWebKitTests
```

- Web tests prove grouped paths, strict snapshot parsing, status/file-action decoration, single selection, origin-loop prevention, rail-only filtering, repeated updates, rail degradation, Svelte slot teardown, and one cleanup.
- WKWebView tests prove vanilla mount beside Pierre, public selection/focus callbacks, styling, keyboard focus transfer, repeated updates, teardown, and bounded recovery without extra channel/WebView.
- Tests assert hunk mutation controls and intents are absent while existing hunk rendering/navigation remains.

**Implementation Guidance:**

- Follow the existing `PierreRendererPort` pattern with a small testable Trees port.
- Reuse the page bridge and lifecycle counters; do not add a window global or channel.
- Use documented host CSS variables and theming. Production code must not traverse private Shadow DOM.

**Allowed Freedom:**

- Layout proportions and compact styling remain implementation choices subject to user-owned UI acceptance.
- A bounded map of Svelte slot mounts is allowed only with deterministic replacement and cleanup.

**Do Not Change:**

- Do not add Git acquisition/native mutations, split rendering, browser storage, network assets, or native toolbar/failure shell.
- Do not add or simulate hunk mutation placement.

**Replan If:**

- Pinned Trees cannot provide documented path updates, single selection/focus, filtering, file-action composition, and deterministic cleanup.
- The production graph includes React/ReactDOM, requires network assets, or lacks complete license evidence.

## Task 3: Bounded Working-Tree Diff Acquisition

**Goal:** Native services acquire and parse staged/unstaged lanes for a captured local repo, produce bounded source-neutral documents and private file-action lookup, and preserve structured hunk rendering without mutation provenance.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitChangesDiffContracts.swift`
- Create: `IbudoServices/Git/GitChangesDiffService.swift`
- Create: `IbudoServices/Git/GitUnifiedPatchParser.swift`
- Create: `IbudoServices/Git/GitUntrackedDiffLoader.swift`
- Create/Test: `GitUnifiedPatchParserSwiftPMTests.swift`, `GitChangesDiffServiceSwiftPMTests.swift`
- Modify/Test: `GitRepositoryMutationServiceSwiftPMTests.swift` only when shared file-action validation needs coverage.

**Contract Delta:**

- Acquire HEAD-to-index and index-to-worktree lanes separately with explicit repo scope, disabled color/external diff/textconv, normal context, machine-stable flags, and bounded output.
- Resolve unborn repositories through an explicit empty-tree base.
- Use status truth for untracked/conflicted paths. Load eligible untracked text only through validated repository-relative paths and `.04` byte/line limits; otherwise emit metadata/fallback.
- Parse lane-specific files and hunks with unique render IDs. Duplicate-looking hunks and overlapping staged/unstaged lanes remain distinct for rendering/navigation only.
- Combined mode groups lane render items under one rail path without merging them into one `DiffFile`.
- Preserve context, no-newline markers, paths, rename/copy, delete/add, modes, submodules, binaries, conflicts, malformed/truncated classifications, and fallback presentation.
- Build a Swift-owned file rail with staged state, counts, fallback/pending/conflict flags, and generation-scoped opaque file action IDs.
- Build private file-action records with captured repo, pane, document, generation, current/related paths, status, pending state, and eligibility. Do not store hunk patches, fingerprints, blob freshness identity, or applyable fragments.
- Keep reads cancellable and output-bounded. Never parse truncated output as complete structured truth.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitUnifiedPatchParserSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitChangesDiffServiceSwiftPMTests
```

- Fixtures cover normal/context/add/delete/no-newline/quoted paths/rename/copy/mode/binary/submodule/conflict/malformed/truncated data, duplicate-looking hunks, and lane-specific render IDs.
- Real repos cover combined staged/unstaged/untracked/partially staged state, clean mode-specific results, unborn HEAD, linked worktree, rename, deletion, binary, conflict, mode-only, submodule, cancellation, timeout, and bounds.
- Untracked files retain file-level Stage when eligible; no hunk carries mutation authority in any case.

**Implementation Guidance:**

- Keep parser phases separate: file sections, headers, hunks/lines, classification, renderer mapping.
- Exact Git argv belongs in acquisition service and is covered by spies plus real repos.
- Do not modify `GitCommandRunner` for standard input; no patch application exists.

**Do Not Change:**

- Do not add mutation orchestration, watchers, app/runtime state, SwiftUI, WebKit, caches, or threshold tuning.

**Replan If:**

- Bounded untracked loading requires bypassing repository-relative path validation or exposing absolute paths to WebKit.
- Required render semantics cannot be preserved in source-neutral contracts without Git service imports.

## Task 4: Captured Changes Runtime, File Mutation Refresh, And SwiftUI Shell

**Goal:** Every Changes pane owns a captured-repo runtime model, presents the SwiftUI shell around the existing renderer handle, and refreshes status/diff state after load, mode change, manual refresh, and file mutation without retargeting or recreating the WebView.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`, `DiffRuntimeComposition.swift`, `RuntimeLaunchComposition.swift`, `RuntimeLaunchInputs.swift`, `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/Runtime/ChangesPaneRuntimeModel.swift`
- Modify: `Ibudo/Runtime/DiffRuntimeCoordinator.swift`, `GitRuntimeCoordinator.swift`
- Create: `IbudoAppShell/Git/ChangesPaneView.swift`, `ChangesPaneViewModels.swift`
- Modify: `IbudoAppShell/Git/DiffRendererNativeHost.swift`
- Create/Test: `IbudoTests/ChangesPaneViewTests.swift`, `RuntimeLaunchBootstrapChangesPaneTests.swift`
- Modify/Test: Git identity and diff renderer component tests.
- Modify: `project.yml`

**Contract Delta:**

- Share the single repository store, operation queue, refresh service, existing file mutation service, and new diff service between sidebar and Changes composition.
- Replace production unavailable document provisioning with a captured-context provider while preserving explicit test overrides.
- Keep one pane model and renderer handle per pane content ID. Model owns captured context, mode, selected file, rail state, request/document/generation identity, status/diff snapshots, file-action lookup, pending file operations, refresh state, last safe document, and inline failure.
- Load/restore validates the captured repo and reacquires status/active lanes. Missing/non-repo capture stays open with Retry and bounded diagnostics.
- Mode changes supersede acquisition, keep the handle/WebView, preserve selection when possible, and request only required lanes.
- Manual refresh always targets captured repo. Focus/sidebar/workspace/SSH changes do not retarget or auto-refresh.
- Refresh retains last safe content, disables affected controls, and accepts results only for matching pane/repo/request/mode/document/generation.
- Reconcile selection by retained path, next row at removed index, previous row, then none.
- Persist only reconstructible context changes; never persist status, documents, action IDs, or pending state.
- `git.open_changes` uses deterministic same-repo pane reuse and selected-file update without one pane per file.
- Present captured repo label, three source modes, Refresh, rail toggle, load/clean/ready/refresh/pending/unavailable/failure/degraded states, and Retry in SwiftUI.
- Existing file Stage/Unstage resolves from current pane snapshot, runs through the shared queue, refreshes status/active lanes after success, and preserves last safe content on failure.
- No runtime model or UI state exists for hunk mutation or stale-hunk rejection.

**Required Evidence:**

```sh
just generate
swift test --filter IbudoCoreSwiftPMTests.ChangesPaneContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/ChangesPaneViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitChangesIdentityTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapDiffRendererTests
```

- Tests use two repos plus local/SSH/non-terminal focus changes and prove captured targeting, three modes, cancellation, last-safe refresh, clean/unavailable state, selection reconciliation, file mutation refresh, and no WebView recreation.
- Shell tests assert semantics and dispatched requests without claiming visual quality.

**Implementation Guidance:**

- Keep pane orchestration in `Ibudo`; do not make `IbudoDiffRuntime` depend on services.
- Keep `DiffRendererNativeHost` passive.
- Preserve direct fixture/unavailable test injection via optional overrides.

**Do Not Change:**

- Do not add hunk mutation routing, watchers, split controls, commit/history/stash/branch/PR surfaces, or browser-style WebKit policy.

**Replan If:**

- Sharing services requires reversing module dependencies.
- Updating pane intent requires persisting live documents or action lookup.

## Task 5: Native-Validated Selection And File Action Routing

**Goal:** SwiftUI, commands, Trees, and Pierre navigation route through current captured pane authority; file mutations refresh current truth and stale/malformed renderer file actions are rejected.

**Files / Ownership:**

- Create: `IbudoCommands/Git/ChangesPaneActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`, `RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Modify: `ChangesPaneRuntimeModel.swift`, `DiffRuntimeCoordinator.swift`, `IbudoRuntime.swift`, `DiffRuntimeComposition.swift`
- Modify: Task 2 web rail/renderer/schema files only for final production intent wiring.
- Create/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ChangesPaneActionSwiftPMTests.swift`
- Modify/Test: action catalog, Changes runtime, bridge, and Trees WebKit suites.

**Contract Delta:**

- Register captured Changes actions for refresh, select file, select mode, toggle rail, Stage/Unstage selected file, and previous/next file/hunk navigation.
- Resolve native/menu/palette actions from the focused live Changes pane; resolve renderer intents from validated bridge pane identity. Never derive repo from followed sidebar context.
- Accept Trees selection only for paths in current native rail snapshot. Update durable selection and synchronize Trees/Pierre with programmatic origin.
- Accept bounded user filter changes only for current identity; restore programmatic values without echo.
- Resolve Trees row actions only through current opaque file action ID and repeat pane/repo/document/generation/path/status/pending/eligibility checks.
- Route Copy through current native source model and existing pasteboard boundary.
- Keep Discard/Comment unavailable. Hunk Stage/Unstage action descriptors, bridge cases, controls, and runtime dispatch must not exist.
- Set file pending before enqueue; ignore older completions that cannot clear newer state.
- On success refresh status and active lanes into a new generation while keeping one renderer handle/WebView.
- On failure preserve last safe content, clear only matching pending state, show bounded pane/file feedback, and append a Git activity event.
- Keep previous/next-hunk navigation as read-only navigation when Trees degrades.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ChangesPaneActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererTreesWebKitTests
```

- Tests prove captured repo routing while sidebar follows another repo, malformed/stale file actions rejected, selection/filter loops suppressed, durable rail state restored, file pending scoped, file Stage/Unstage refreshes status/lanes, Copy preserves behavior, and no hunk mutation action can dispatch.
- Hosted evidence proves partially staged files retain distinct lanes, untracked files retain eligible file Stage, and hunk rendering/navigation exposes no mutation controls.

**Implementation Guidance:**

- Follow existing `GitActionHandlers` and runtime-reference patterns, but availability comes from current Changes pane state.
- Keep production renderer consumer narrow: validate identity, resolve pane, translate to stable action request.

**Do Not Change:**

- Do not expose repo roots, pathspecs, Git commands, or mutation flags in renderer intents.
- Do not add destructive, line-level, bulk, watcher, history, stash, branch, PR, remote, composer, or hunk mutation behavior.

**Replan If:**

- Renderer file mutation cannot be revalidated entirely from current native state and opaque identity.
- Routing requires weakening generation checks or using follow-mode repo authority.

## Task 6: Restore, Lifecycle, Diagnostics, And End-To-End Completion

**Goal:** Restored and long-lived Changes panes preserve reconstructible intent, clean up acquisition/file-action/renderer resources, expose bounded diagnostics, and satisfy amended `.05` criteria through automated evidence.

**Files / Ownership:**

- Modify: `ChangesPaneRuntimeModel.swift`, `DiffRuntimeCoordinator.swift`, `DiffRuntimeTerminationSequence.swift`, `GitRuntimeCoordinator.swift`
- Modify: existing persistence/context helpers only for reconstructible Changes intent.
- Modify/Test: session restore, Changes runtime, bridge, and Trees component suites.
- Create/Test: `IbudoTests/ChangesPaneHostedAppTests.swift`
- Modify: `project.yml`

**Contract Delta:**

- Persist captured repo/repository ID, source provenance, selected file, source mode, unified display, rail state, and validated hints only.
- Restore reacquires status/diff truth; never restore action IDs, pending state, snapshots, or documents.
- Missing/non-repo capture remains open with Retry; successful retry refreshes same pane/runtime.
- Pane close cancels acquisition/result delivery, clears private file-action lookup and pending state, removes observations/tasks, and releases pane-keyed renderer.
- Workspace/tab reconciliation removes only dead pane IDs; moving pane preserves content ID, model, capture, and renderer.
- Termination persists validated hints first, then cancels acquisition/file operations and releases Trees, Pierre, workers, handlers, tasks, and WebViews through existing ordering.
- Content-process termination preserves native truth, performs at most existing bounded recovery, remounts one Trees/Pierre surface, and rejects old-session events.
- Emit bounded traces for acquisition, parsing/fallback, refresh, file action dispatch/result, Trees degradation, recovery, and cleanup. Append Git activity for user-triggered acquisition/file-mutation failures.
- Diagnostics may include pane/repository identity, mode, request/document/generation, operation family, lane, size, duration, result, and stable code; never source text, absolute roots, raw Git output, environment, or unbounded filenames.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererTreesWebKitTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/ChangesPaneHostedAppTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/DiffRendererHostedAppTests
```

- Restore tests prove fresh acquisition, selection/mode/rail/hint restoration, removed-path cleanup, unavailable capture retention, and absence of persisted live authority.
- Lifecycle tests prove cancellation, lookup/pending cleanup, deterministic Trees/Svelte/Pierre/worker/handler/task/WebView release, and rejection of old-session events.
- Hosted tests prove non-retargeting, three source modes from a real repo, file Stage/Unstage refresh, hunk rendering/navigation without mutation controls, and renderer recovery retaining native state.
- Trace/activity tests assert stable codes, bounded allowlist metadata, and negative assertions for source content, raw output, and absolute paths.

**Implementation Guidance:**

- Reuse `.04` termination ordering and weak-observer patterns; do not create a second shutdown path.
- Use deterministic clocks/IDs for trace assertions and real temporary repos only where mocks cannot prove behavior.

**Do Not Change:**

- Do not add manual UI acceptance, hunk mutation, split rendering, watcher coordination, downstream Git workflows, remote Git, or large-repo hardening.

**Replan If:**

- Restore requires live document/action authority across launches.
- Cleanup cannot prove release after bounded async settling.

## Final Verification

Run all commands under the local command policy and confirm every selector executes at least one test.

### Frontend And Production Bundle

```sh
just diff-renderer-check
just diff-renderer-test
just diff-renderer-build
just diff-renderer-verify
```

- Exact `@pierre/diffs` 1.2.12 and vanilla `@pierre/trees` 1.0.0-beta.5 plus required Preact/runtime dependencies are present.
- React/ReactDOM, network runtime assets, undeclared resources, source/fixture metadata, and private entries are absent.

### Pure SwiftPM Contracts And Git Services

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

- Contract, parser, acquisition, queue, file mutation, action catalog, pane identity, and persistence-intent suites pass.
- Source/test scans confirm no hunk mutation action, capability, opaque authority, service, `git apply`, or standard-input patch contract was added.

### Component And Hosted Runtime

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitChangesIdentityTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapDiffRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererTreesWebKitTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/ChangesPaneHostedAppTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/DiffRendererHostedAppTests
```

- Captured identity, non-retargeting, three modes, rail synchronization, file actions, refresh, restore, degradation, recovery, cleanup, hunk navigation, and one pane-keyed WebView/channel pass in runtime boundaries.

### Build, Bundle, Lint, And Scope

```sh
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
rg -n "@pierre/(trees|diffs)/react|react-dom|\.shadowRoot" IbudoWebAssets/DiffRenderer/web/src IbudoWebAssets/DiffRenderer/web/scripts
rg -n "stageHunk|unstageHunk|GitHunkMutation|git apply|standardInput" IbudoCore IbudoServices IbudoCommands Ibudo IbudoAppShell IbudoDiffRuntime IbudoWebAssets/DiffRenderer/web/src SwiftPMTests IbudoTests
```

- App builds from bundled assets without frontend installation/rebuild.
- SwiftLint exits with zero `file_length` errors; warning-level findings are accepted.
- Diff check is clean.
- The React/private-DOM scan returns no production matches.
- The hunk-mutation scan returns no new `.05` implementation matches; any pre-existing unrelated generic command-runner standard-input support must be reviewed rather than assumed to belong to `.05`.

## Completion Evidence Map

| Requirement | Completion evidence |
| --- | --- |
| Changes pane captures repo root at creation. | Context/store tests, runtime identity, restore, and captured-repo traces. |
| Focusing another terminal does not retarget the pane. | Two-repo plus SSH/non-terminal runtime and hosted tests. |
| Unified and split modes work if included. | Combined/Unstaged/Staged use unified rendering; split controls and payloads remain absent. |
| File-level Stage/Unstage updates status. | Existing shared-queue real-repo tests plus captured-pane refresh and current-generation renderer evidence. |
| File rail is web-rendered safely beside Pierre. | Exact vanilla Trees graph, strict snapshots/intents, WKWebView lifecycle, and rail-only degradation. |
| Selected file and pane intent survive safely. | Same-repo reuse, deterministic reconciliation, restore/reacquisition, and origin-loop tests. |
| Hunks remain render/navigation-only. | Contract, web, command, runtime, and source-scan evidence proves no hunk mutation authority or control. |

Completion does not include hunk mutation, stale-hunk validation, split rendering, discard, line staging, watcher coordination, history/stash/branch/PR workflows, composer chips, remote Git, or large-repository hardening.
