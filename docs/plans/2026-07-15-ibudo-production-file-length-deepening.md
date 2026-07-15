# Ibudo Production File-Length Deepening Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Eliminate production SwiftLint `file_length` errors without changing tests, product behavior, or public interfaces. The approved maximum is 1,000 lines; project configuration changes remain limited to the required SessionRestore decoder unit-target entry.

**Architecture:** Use three risk-ordered waves. First move already-distinct declarations and pure projections, then move cohesive stateful implementation, then deepen the three coupled state machines behind narrow internal interfaces. Every extraction preserves the original state owner and observable ordering unless the specification explicitly assigns that state to the new deep module.

**Tech Stack:** Swift 6, SwiftUI, AppKit, XCTest, SwiftPM Testing, XcodeGen, SwiftLint, `swift-format`, `just`.

**Source Spec:** `docs/specs/2026-07-15-ibudo-production-file-length-deepening-design.md`

---

## Execution Rules

- Stay on the current branch.
- Do not commit, stage, push, create a pull request, or create a worktree.
- Do not edit `IbudoTests/**` or `SwiftPMTests/**`.
- Edit `.swiftlint.yml` only to set `file_length.error` to `1000`. Edit `project.yml` only to add
  `Ibudo/SessionRestoreRowDecoder.swift` to the existing `IbudoUnitTests`
  source allowlist.
- Do not add tests. Existing tests are the immutable oracle.
- Do not add lint suppressions, compatibility shims, test-only seams, or unrelated cleanup.
- Run Xcode/Swift/SwiftLint/`just` commands using the repository's shared environment and DerivedData configuration.
- Keep Xcode test execution serial through the existing `just` recipes.
- Use `-enableCodeCoverage NO` through the existing recipes.
- After every task, run specification review and code-quality review before advancing.
- A review finding may be fixed only inside the current task's file ownership and specification contract.
- Replan rather than edit tests when an extraction breaks a test-facing interface.

## Protected Baseline

Before Task 1, record:

```sh
git branch --show-current
git rev-parse HEAD
git status --short
git diff --name-only -- IbudoTests SwiftPMTests project.yml .swiftlint.yml
swiftlint lint --no-cache --reporter json > "$TMPDIR/ibudo-file-length-baseline.json" || true
```

Expected:

- protected diff is empty;
- the baseline contains 19 production `file_length` errors;
- existing unrelated lint debt is recorded rather than treated as new work.

After every task before Task 12:

```sh
git diff --exit-code -- IbudoTests SwiftPMTests project.yml .swiftlint.yml
git diff --check
```

Expected: both commands produce no output and exit successfully.

From Task 12 onward, the test trees must still have no diff. The only
`.swiftlint.yml` diff may be `file_length.error: 1000`, and the only
`project.yml` diff must be the approved decoder membership entry.

## File and Ownership Map

### Wave 1: existing physical ownership

- Modify: `Ibudo/TerminalExitRouter.swift`
  Retains terminal-exit policy and lifecycle mutation.
- Create: `Ibudo/TerminalActivityEventRecorder.swift`
  Owns terminal lifecycle activity and trace projection.
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
  Retains `GitPanelModel` and resolved projection.
- Create: `IbudoAppShell/Git/GitPanelTransientState.swift`
  Owns transient Git panel state.
- Create: `IbudoAppShell/Git/GitPanelPresentationModels.swift`
  Owns Git panel row/tree/history presentation values.
- Modify: `IbudoStorage/FileSearch/FileSearchIndexStore.swift`
  Retains SQL operations, transactions, and fallback policy.
- Create: `IbudoStorage/FileSearch/FileSearchStoredModels.swift`
  Owns stored snapshot/result/measurement values.
- Create: `IbudoStorage/FileSearch/FileSearchIndexRowCodec.swift`
  Owns row/status/summary/date mapping.
- Modify: `Ibudo/FileTree/FileTreeRuntimeModel.swift`
  Retains root lifecycle, loading, acceptance, and diagnostics.
- Create: `Ibudo/FileTree/FileTreeRuntimeContracts.swift`
  Owns loader aliases and runtime target vocabulary.
- Create: `Ibudo/FileTree/FileTreePresentationRetention.swift`
  Owns deterministic presentation retention.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  Retains workspace navigation, canvas, sidebar, status, and shell chrome.
- Create: `IbudoAppShell/AppChrome/ComposerDrawerView.swift`
  Owns composer drawer, focus requests, AppKit editor, responder, and key routing.
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Retains `FileTreePanelModel` request/projection behavior.
- Create: `IbudoAppShell/FileTree/FileTreePanelPresentationModels.swift`
  Owns file-tree panel presentation vocabulary.
- Create: `IbudoAppShell/FileTree/FileTreePanelViewState.swift`
  Owns view state and keyboard/local intents.
- Modify: `IbudoAppShell/FilePreview/FilePreviewMarkdownRenderedView.swift`
  Retains rendered SwiftUI views.
- Create: `IbudoAppShell/FilePreview/FilePreviewMarkdownContent.swift`
  Owns content values, parser, cache, and table layout.
- Create: `IbudoAppShell/FilePreview/FilePreviewMarkdownInteraction.swift`
  Owns link resolution/activation and inline rendering.
- Modify: `IbudoCommands/ShortcutResolution.swift`
  Retains effective-map construction, conflicts, and lookup.
- Create: `IbudoCommands/ShortcutResolutionModels.swift`
  Owns resolved values, diagnostics, entries, and build result.

### Wave 2: stateful cohesive implementation

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Create: `Ibudo/CommandRoutingEventDispatch.swift`
- Create: `Ibudo/CommandRoutingDiagnostics.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Create: `Ibudo/IbudoAppCommands.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Create: `Ibudo/TerminalRuntimeTraceRecording.swift`
- Create: `Ibudo/TerminalRuntimeHostRendering.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Create: `Ibudo/PaneActionLifecycleDispatch.swift`
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Create: `Ibudo/LocalControl/LocalControlTerminalContextLifecycle.swift`
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Create: `IbudoAppShell/Focus/FocusTransitionDiagnostics.swift`
- Create: `IbudoAppShell/Focus/FocusResponderAdapter.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Create: `IbudoCommands/BuiltInActionRegistry.swift`
- Create: `IbudoCommands/BuiltInActionHandlers.swift`
- Create: `IbudoCommands/BuiltInPaneActionDescriptors.swift`
- Create: `IbudoCommands/BuiltInFileActionDescriptors.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- Create: `IbudoCommands/LocalControl/LocalControlProtocolModels.swift`
- Create: `IbudoCommands/LocalControl/LocalControlDecoding.swift`

### Wave 3: deep state-machine modules

- Modify: `Ibudo/SessionRestorePlanner.swift`
- Create: `Ibudo/SessionRestoreRowDecoder.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Create: `Ibudo/Git/GitFocusedRepoMutationCoordinator.swift`
- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
- Create: `Ibudo/FileSearch/FileSearchSnapshotReconciler.swift`

## Task 1: Capture Baseline and Enforce Protected Scope

**Goal:** Establish reproducible lint, line-count, test, branch, and protected-file evidence before production movement.

**Files / Ownership:**

- Discovery: the 19 source files named in the specification.
- Protected: `IbudoTests/**`, `SwiftPMTests/**`, `project.yml`, `.swiftlint.yml`.

**Contract Delta:** None.

**Required Evidence:**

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

Record exact pass counts and the structured SwiftLint baseline. Confirm the 19
target files and their current line counts.

**Do Not Change:** Any repository file.

**Replan If:** Protected paths are already dirty, a baseline suite fails
deterministically, or the structured lint inventory differs from the approved
19-file scope.

## Task 2: Separate Terminal Exit and Git Panel Presentation Ownership

**Goal:** Move two already-distinct implementation families without changing
their interfaces or runtime state.

**Files / Ownership:**

- Modify/Create the `TerminalExitRouter` and Git panel files listed in Wave 1.
- Test oracle only: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`.
- Test oracle only: `IbudoTests/GitPanelViewTests.swift`.

**Contract Delta:**

- `TerminalActivityEventRecorder` moves intact.
- Git transient and presentation values move intact.
- Terminal exit ordering, Git panel requests, labels, tree projection, and
  observable model equality remain exact.

**Required Evidence:**

```sh
swiftlint lint --no-cache Ibudo/TerminalExitRouter.swift
swiftlint lint --no-cache Ibudo/TerminalActivityEventRecorder.swift
swiftlint lint --no-cache IbudoAppShell/Git/GitPanelModels.swift
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/GitPanelViewTests'
just build-debug-app
```

Expected: original and new files have no `file_length` error; selectors and
build pass; protected diff remains empty.

**Allowed Freedom:** File-local ordering and declaration grouping.

**Do Not Change:** Exit policy, trace/activity values, Git model interface, tests.

**Replan If:** Moving declarations requires public access changes or changes
terminal/Git behavior.

## Task 3: Separate File-Search Storage Mapping

**Goal:** Keep database policy in the store while moving stored vocabulary and
pure row codecs behind their owned modules.

**Files / Ownership:**

- Modify/Create the `FileSearchIndexStore` files listed in Wave 1.
- Test oracle only: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexStoreSwiftPMTests.swift`.

**Contract Delta:**

- Public store interface and stored value interfaces remain exact.
- SQL, transaction, retained-snapshot fallback, measurement timing, and date
  semantics remain exact.
- The row codec is internal and lossless.

**Required Evidence:**

```sh
swift test --filter FileSearchIndexStoreSwiftPMTests
swiftlint lint --no-cache IbudoStorage/FileSearch/FileSearchIndexStore.swift
swiftlint lint --no-cache IbudoStorage/FileSearch/FileSearchIndexRowCodec.swift
just build-debug-app
```

**Allowed Freedom:** Codec naming details may adapt to existing storage conventions.

**Do Not Change:** Schema, SQL, migration behavior, tests, stored payload shape.

**Replan If:** A codec extraction changes persisted values, query ordering, or
measurement boundaries.

## Task 4: Extract File-Tree Presentation Retention

**Goal:** Give deterministic presentation retention one locality while keeping
async root lifecycle in `FileTreeRuntimeModel`.

**Files / Ownership:**

- Modify/Create the `FileTreeRuntimeModel` files listed in Wave 1.
- Test oracle only: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.

**Contract Delta:**

- Loader aliases and runtime target move intact.
- Presentation-retention snapshot and reconciliation move together.
- Generations, task cancellation, stale-result rejection, selection retention,
  filters, failure reporting, and trace behavior remain exact.

**Required Evidence:**

```sh
swiftlint lint --no-cache Ibudo/FileTree/FileTreeRuntimeModel.swift
swiftlint lint --no-cache Ibudo/FileTree/FileTreePresentationRetention.swift
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests'
just build-debug-app
```

**Do Not Change:** Test files, root identity, async lifecycle, watcher behavior.

**Replan If:** Mutable async state must become broadly internal or move into the
pure retention module.

## Task 5: Separate App-Shell Presentation Modules

**Goal:** Give composer, file-tree panel vocabulary, Markdown content, and
Markdown interaction independent physical ownership.

**Files / Ownership:**

- Modify/Create the AppShell files listed in Wave 1.
- Test oracle only: `IbudoTests/FileTreePanelViewTests.swift`.
- Test oracle only: `IbudoTests/FilePreviewPaneViewTests.swift`.
- Test oracle only: existing command-routing keyboard and composer tests.

**Contract Delta:**

- Declarations and complete private helper families move together.
- SwiftUI output, accessibility, focus requests, responder behavior, key routing,
  Markdown parsing, link resolution, cache eviction, and action requests remain exact.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/FileTreePanelViewTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/FilePreviewPaneViewTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/CommandRoutingLaunchBootstrapTests'
just build-debug-app
```

Run SwiftLint on every changed and new AppShell file and confirm none has a
`file_length` error or a newly introduced rule finding.

**Allowed Freedom:** Exact declaration order inside an ownership file.

**Do Not Change:** View output, action IDs, focus timing, AppKit responder logic,
test sources.

**Replan If:** A move requires changing SwiftUI/AppKit lifecycle or widening a
private mutable editor state.

## Task 6: Separate Shortcut Resolution Vocabulary

**Goal:** Move shortcut values and diagnostics without splitting effective-map
construction or conflict policy.

**Files / Ownership:**

- Modify/Create the `ShortcutResolution` files listed in Wave 1.
- Test oracle only: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`.

**Contract Delta:** Public values move intact; resolution, context graph,
conflict ordering, leader behavior, and lookup remain exact.

**Required Evidence:**

```sh
swift test --filter EffectiveShortcutMapSwiftPMTests
swift test --filter ShortcutContextGraphSwiftPMTests
swift test --filter ShortcutRouterSwiftPMTests
swiftlint lint --no-cache IbudoCommands/ShortcutResolution.swift
just build-debug-app
```

**Do Not Change:** Keymap behavior, diagnostics, public interfaces, tests.

**Replan If:** Value movement changes `Equatable`, `Sendable`, ordering, or
encoded/configured behavior.

## Task 7: Separate Command-Routing Event Dispatch and Diagnostics

**Goal:** Keep central command routing while concentrating event-state and
diagnostic implementation in owned modules.

**Files / Ownership:**

- Modify/Create the command-routing files listed in Wave 2.
- Test oracle only: command-routing route, keyboard-dispatch, activity, runtime,
  and view-menu tests under `IbudoTests/`.

**Contract Delta:**

- Monitor/native-key/leader-timeout/fallback suppression/confirmation behavior
  moves with its state.
- Diagnostic projection moves intact.
- Central `ActionRegistry`, dispatch ordering, menu fallback identity, timeout
  cancellation, and actor isolation remain exact.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/CommandRoutingLaunchBootstrapTests'
just build-debug-app
```

Run SwiftLint on all three command-routing files.

**Do Not Change:** Action registry ownership, dispatch behavior, tests, shortcuts.

**Replan If:** Static suppressor lifetime, main-actor isolation, or dispatch order
cannot remain exact.

## Task 8: Separate App Commands and Terminal Runtime Rendering

**Goal:** Keep app bootstrap and terminal preparation focused while moving menu
adapters, terminal trace projection, and host rendering to owned modules.

**Files / Ownership:**

- Modify/Create the `IbudoApp` and `TerminalRuntimeBootstrap` files listed in Wave 2.
- Test oracle only: `IbudoTests/TerminalRuntimeBootstrapTests.swift`.
- Test oracle only: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`.
- Test oracle only: integration command-routing and workspace-tab tests.

**Contract Delta:**

- Command/menu adapter extension moves intact.
- Trace projection and host rendering move as complete families.
- App startup, scene lifecycle, menu suppression, terminal preparation, host
  attachment, resize dedupe, focus presentation, and tracing remain exact.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
just integration-test
just build-debug-app
```

Run SwiftLint on all changed/new app and terminal files.

**Do Not Change:** App scenes, terminal adapter interface, host lifecycle, tests.

**Replan If:** More than the minimum named app properties require access
widening or host rendering changes lifecycle timing.

## Task 9: Separate Pane Lifecycle and Focus Diagnostics

**Goal:** Concentrate pane close/split lifecycle and focus diagnostics/responder
inspection without changing state transition order.

**Files / Ownership:**

- Modify/Create the pane-action and focus files listed in Wave 2.
- Test oracle only: terminal close-policy tests.
- Test oracle only: `IbudoTests/FocusTransitionCoordinatorTests.swift`.

**Contract Delta:**

- Split/close/confirmation/cleanup/survivor-refocus move together.
- Focus trace projection and responder inspection move together.
- Focus claims, pending realization, async rollback, close ordering, and route
  context remain exact.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/FocusTransitionCoordinatorTests'
just component-test
just build-debug-app
```

**Do Not Change:** Pane/focus behavior, action results, actor isolation, tests.

**Replan If:** Close rollback or focus ordering changes, or broad mutable state
must become internal.

## Task 10: Separate Built-In Action Families

**Goal:** Preserve one ordered action catalog while giving registry overloads,
handler values, pane descriptors, and file descriptors owned modules.

**Files / Ownership:**

- Modify/Create the `BuiltInActions` files listed in Wave 2.
- Test oracle only: built-in catalog, action-registry, pane, file-preview,
  file-tree, file-search, shortcut, and dispatcher SwiftPM tests.

**Contract Delta:**

- Existing descriptor and handler interfaces remain exact.
- Descriptor array order, IDs, payload schemas, availability, confirmation,
  mutation flags, and activity flags remain exact.
- Only shared descriptor-construction helpers may become internal.

**Required Evidence:**

```sh
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter ActionRegistrySwiftPMTests
swift test --filter PaneActionSwiftPMTests
swift test --filter FilePreviewActionSwiftPMTests
swift test --filter FileTreeActionSwiftPMTests
swift test --filter FileSearchDiagnosticActionSwiftPMTests
just build-debug-app
```

Run SwiftLint on every changed/new built-in action file.

**Do Not Change:** Action IDs, ordering, schemas, flags, tests.

**Replan If:** Descriptor ordering cannot remain byte-for-byte equivalent or
shared helpers would expose mutable state.

## Task 11: Separate Local-Control Protocol and Runtime Lifecycle

**Goal:** Give strict wire decoding and terminal-tool lifecycle independent
locality while preserving endpoint authorization and response behavior.

**Files / Ownership:**

- Modify/Create all local-control files listed in Wave 2.
- Test oracle only: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`.
- Test oracle only: `IbudoTests/LocalControlEndpointTests.swift`.

**Contract Delta:**

- Wire values, strict decoders, and response encoding retain exact JSON behavior.
- Nvim/tmux registration and freshness lifecycle move together.
- Request bounds, unknown-key rejection, source authorization, identity
  generations, stale rejection, diagnostics, and responses remain exact.

**Required Evidence:**

```sh
swift test --filter LocalControlEnvelopeSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/LocalControlEndpointTests'
just build-debug-app
```

Run SwiftLint on every changed/new local-control file.

**Do Not Change:** Wire protocol, security policy, endpoint authority, tests.

**Replan If:** Any JSON fixture, diagnostic code, source check, or freshness
decision changes.

## Task 12: Deepen Session-Restore Row Decoding

**Goal:** Put restore decoding, sanitation, validation, and warning production
behind one decoded-session interface while retaining planner policy.

**Files / Ownership:**

- Modify/Create the session-restore files listed in Wave 3.
- Test oracle only: `IbudoTests/SessionRestorePlannerTests.swift`.
- Test oracle only: runtime session-restore and SQLite inspection tests.

**Contract Delta:**

- Decoder owns row ordering, payload versions, ID normalization, pane-context
  sanitation, layout validation, and warning production.
- Planner retains defaults/recovery, projection, launch candidates, focus, and
  final plan construction.
- Warning order, recovery selection, legacy compatibility, and browser/file
  fallback behavior remain exact.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests 'IbudoUnitTests/SessionRestorePlannerTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just session-restore-sqlite-inspection-test
just build-debug-app
```

Run SwiftLint on planner and decoder.

**Allowed Freedom:** Internal aggregate naming may adapt to existing restore vocabulary.

**Do Not Change:** Persistence schema, plan interface, warnings, tests.

**Replan If:** Planned intermediate state leaks across the seam or warning/fallback
order changes.

## Task 13: Deepen Focused-Git Mutation Ownership

**Goal:** Make mutation adapters and pending-operation gates one deep internal
module while leaving the runtime model authoritative for published panel state.

**Files / Ownership:**

- Modify/Create the focused-Git files listed in Wave 3.
- Test oracle only: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`.

**Contract Delta:**

- Mutation coordinator owns file/bulk/commit adapters, pending identities, and
  duplicate-operation refusal.
- Runtime model remains authoritative for retargeting, cache/refresh, drafts,
  inline failures, activity, traces, and published state.
- Mutation and refresh order remains exact.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests'
just build-debug-app
```

Run SwiftLint on model and coordinator.

**Do Not Change:** Git commands, observable state, activity/traces, tests.

**Replan If:** The coordinator becomes a closure bag, model state ownership is
duplicated, or retarget/refresh behavior changes.

## Task 14: Deepen File-Search Snapshot Reconciliation

**Goal:** Give coalescing, acceptance, cancellation, storage gates, and rebuild
handoff one deep module without regressing startup performance or presentation.

**Files / Ownership:**

- Modify/Create the file-search runtime files listed in Wave 3.
- Test oracle only: `IbudoTests/FileSearchRuntimeTests.swift`.

**Contract Delta:**

- Reconciler owns active snapshot loads, identical-request coalescing,
  generation/token acceptance, cancellation, storage gates, rebuild handoff,
  stale rejection, and published-snapshot reuse.
- Store retains per-tab presentation, search tasks, selection, lifecycle, and
  diagnostic-action ownership.
- Trace names/attributes and startup timing behavior remain exact.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests 'IbudoComponentTests/FileSearchRuntimeTests'
just build-debug-app
```

Run SwiftLint on store, reconciler, and rebuild coordinator. Inspect the runtime
trace when launch-level behavior is affected.

**Do Not Change:** Coalescing semantics, storage/index policy, diagnostics, tests.

**Replan If:** The reconciler duplicates per-tab presentation state, starts work
earlier, changes cancellation, or alters trace timing.

## Task 15: Final Formatting, Lint Inventory, and Regression Proof

**Goal:** Prove the exact final workspace meets the specification.

**Files / Ownership:** No new implementation ownership.

**Required Evidence:**

Run serially:

```sh
just format
just generate
just unit-test
just component-test
just integration-test
just swiftpm-test
just session-restore-sqlite-inspection-test
just session-persistence-sqlite-inspection-test
just build-debug-app
just lint
```

Then verify:

```sh
git diff --exit-code -- IbudoTests SwiftPMTests
git diff -- .swiftlint.yml
git diff -- project.yml
git diff --check
git diff --cached --name-only
```

Run no-index whitespace checks for every untracked production file. Generate a
structured SwiftLint report and prove:

- no production `file_length` error exists;
- each of the 19 original files is at or below 1,000 lines;
- every new production file is at or below 1,000 lines;
- no non-`file_length` production rule count increases relative to Task 1;
- all test and build recipes pass;
- the only `project.yml` diff is the approved decoder membership entry;
- the only `.swiftlint.yml` diff is `file_length.error: 1000`;
- no file is staged;
- the branch is unchanged and no commit was created.

`just lint` may exit nonzero only for the recorded deferred lint inventory.

**Do Not Change:** Any source while interpreting final evidence. Reopen the
responsible task if a verification failure requires a fix.

**Replan If:** Passing requires a test edit, lint suppression, configuration
change, or work outside the 19-file ownership map.
