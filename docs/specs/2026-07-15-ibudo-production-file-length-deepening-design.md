# Ibudo Production File-Length Deepening Design

Date: 2026-07-15

Status: approved direction; implementation pending

## Goal

Eliminate the original SwiftLint `file_length` errors through cohesive,
ownership-aligned modules. The approved production maximum is 1,000 lines.

The result must improve locality and module depth rather than satisfy lint with
arbitrary file extensions.

## Success Criteria

- All 19 in-scope production files contain at most 1,000 lines.
- No production file has a `file_length` error after the change.
- Every new production file also contains at most 1,000 lines.
- No new production lint finding is introduced by an extraction.
- Existing public interfaces and observable behavior remain unchanged.
- Existing tests remain the independent oracle and pass without modification.

## Non-Goals

- Do not address production `file_length` warnings between 501 and 1,000
  lines unless a warning disappears as a direct consequence of an in-scope
  extraction.
- Do not address test-file lint findings.
- Do not add lint suppressions. The only lint-policy change permitted is the
  approved `file_length.error` increase from 800 to 1,000.
- Do not add features, change product behavior, or perform unrelated cleanup.
- Do not add compatibility shims, test-only seams, or speculative protocols.
- Do not change dependencies, schemes, or build settings. The only target-
  membership change permitted is adding `Ibudo/SessionRestoreRowDecoder.swift`
  to the existing `IbudoUnitTests` source allowlist in `project.yml`.

## Immutable Test Oracle

These paths must remain byte-for-byte unchanged:

- `IbudoTests/**`
- `SwiftPMTests/**`

No test edit is permitted for this work. If an extraction requires a test
signature change, the extraction design is wrong and must be revised.

`.swiftlint.yml` may differ only by the approved `file_length.error: 1000`
change. `project.yml` may differ only by the single `IbudoUnitTests` source-
membership entry named above.

## Architecture Rules

### Ownership before line count

Every new file must own a cohesive module or a cohesive part of a module's
implementation. A cross-file extension that only relocates methods while
exposing private state is not acceptable.

### Stable interfaces

Production call sites must keep their existing interfaces. Internal access may
be widened only for a named extraction seam and only when moving the state with
the behavior would be less local.

No public declaration may gain broader access.

### Preserve observable contracts

The following remain exact:

- action descriptor identity and ordering;
- command-routing ownership, suppression, confirmation, and dispatch order;
- actor isolation and main-thread behavior;
- startup, restore, terminal, and focus sequencing;
- strong and weak capture semantics;
- task creation, cancellation, token, generation, and stale-result behavior;
- activity events, trace names, attributes, status, and ordering;
- local-control decoding, validation, authorization, and freshness rules;
- Git mutation, refresh, pending-operation, and stale-snapshot behavior;
- file-search reconciliation, coalescing, storage gates, and index timing;
- file-tree selection, presentation retention, and failure behavior;
- rendered Markdown parsing, link resolution, and view output.

### Extraction acceptance

Each extraction must pass the deletion test: deleting the new module would
return its owned complexity to callers or to the original file. Pass-through
modules and closure bags are prohibited.

## Implementation Waves

The waves are ordered by behavioral risk. A wave does not begin until the
previous wave passes focused verification and review.

### Wave 1: Existing physical ownership

These files already contain declarations or pure implementation families that
can move together without changing runtime state ownership.

#### `Ibudo/TerminalExitRouter.swift`

- Create `Ibudo/TerminalActivityEventRecorder.swift`.
- Move `TerminalActivityEventRecorder` intact.
- Keep exit policy, terminal destruction, pane mutation, surface sync, and
  survivor focus in `TerminalExitRouter`.
- Do not change the recorder interface or event projection.

#### `IbudoAppShell/Git/GitPanelModels.swift`

- Create `IbudoAppShell/Git/GitPanelTransientState.swift`.
- Move the focused-repository state projection and transient panel state.
- Create `IbudoAppShell/Git/GitPanelPresentationModels.swift`.
- Move row, tree, section, history, and stash presentation declarations.
- Keep `GitPanelModel` and its private resolved projection together.
- Do not change public model interfaces.

#### `IbudoStorage/FileSearch/FileSearchIndexStore.swift`

- Create `IbudoStorage/FileSearch/FileSearchStoredModels.swift`.
- Move stored snapshot, stored result, and read-measurement values intact.
- Create `IbudoStorage/FileSearch/FileSearchIndexRowCodec.swift`.
- Move row decoding and status, summary, and date codecs behind one internal
  row-codec interface.
- Keep SQL operations, transactions, fallback policy, and store interface in
  `FileSearchIndexStore`.

#### `Ibudo/FileTree/FileTreeRuntimeModel.swift`

- Create `Ibudo/FileTree/FileTreeRuntimeContracts.swift`.
- Move runtime loader aliases and `FileTreeRuntimeTarget` intact.
- Create `Ibudo/FileTree/FileTreePresentationRetention.swift`.
- Move deterministic presentation-retention behavior and its owned snapshot
  value behind one reconciliation interface.
- Keep root lifecycle, async loading, generation acceptance, and diagnostics in
  `FileTreeRuntimeModel`.

#### `IbudoAppShell/AppChrome/AppShellRegions.swift`

- Create `IbudoAppShell/AppChrome/ComposerDrawerView.swift`.
- Move `ComposerDrawerView`, composer focus request tracking, the AppKit text
  editor, responder, key router, and composer focus trace projection together.
- Keep workspace navigation, pane canvas, sidebar, status bar, and common shell
  chrome in `AppShellRegions.swift`.
- Preserve responder and focus-request ordering exactly.

#### `IbudoAppShell/FileTree/FileTreePanelModels.swift`

- Create `IbudoAppShell/FileTree/FileTreePanelPresentationModels.swift`.
- Move header, content, search identity/snapshot, failure, row, and row-child
  declarations intact.
- Create `IbudoAppShell/FileTree/FileTreePanelViewState.swift`.
- Move `FileTreePanelViewState` and its owned keyboard/local intent declarations.
- Keep `FileTreePanelModel` and its request/projection implementation together.

#### `IbudoAppShell/FilePreview/FilePreviewMarkdownRenderedView.swift`

- Create `IbudoAppShell/FilePreview/FilePreviewMarkdownContent.swift`.
- Move rendered content values, cache, block parser, and table-layout values
  together.
- Create `IbudoAppShell/FilePreview/FilePreviewMarkdownInteraction.swift`.
- Move link resolution, link activation, and inline rendering together.
- Keep SwiftUI document/block/list/code/table views in
  `FilePreviewMarkdownRenderedView.swift`.

#### `IbudoCommands/ShortcutResolution.swift`

- Create `IbudoCommands/ShortcutResolutionModels.swift`.
- Move resolved shortcut values, diagnostics, effective entry values, and the
  build-result value intact.
- Keep `EffectiveShortcutMap` construction, conflict resolution, lookup, and
  key eligibility together.

### Wave 2: Stateful but cohesive implementation

These extractions move complete behavior families while preserving the original
state owner and observable ordering.

#### `Ibudo/CommandRoutingLaunchBootstrap.swift`

- Create `Ibudo/CommandRoutingEventDispatch.swift`.
- Move native-key identity, fallback suppression, leader-timeout state, monitor
  routing, and confirmation dispatch together.
- Create `Ibudo/CommandRoutingDiagnostics.swift`.
- Move diagnostic/result mapping together.
- Keep runtime construction, central registry assembly, and launch binding in
  `CommandRoutingLaunchBootstrap`.
- Preserve the single central `ActionRegistry` contract from ADR 05.

#### `Ibudo/IbudoApp.swift`

- Create `Ibudo/IbudoAppCommands.swift`.
- Move the command/menu adapter extension intact.
- Keep app bootstrap, scene construction, lifecycle ownership, and window
  presentation in `IbudoApp.swift`.
- Widen only the minimum app properties required by the moved extension from
  file-local to module-internal access.

#### `Ibudo/TerminalRuntimeBootstrap.swift`

- Create `Ibudo/TerminalRuntimeTraceRecording.swift`.
- Move terminal trace-to-activity projection together.
- Create `Ibudo/TerminalRuntimeHostRendering.swift`.
- Move host repair, AppKit container, resize/focus presentation, and SwiftUI
  representable declarations together.
- Keep cwd resolution, environment construction, registry assembly, terminal
  preparation, and renderer composition in `TerminalRuntimeBootstrap`.

#### `Ibudo/PaneActionRuntimeDispatch.swift`

- Create `Ibudo/PaneActionLifecycleDispatch.swift`.
- Move split, close, confirmation, terminal cleanup, survivor selection, and
  lifecycle refocus behavior together.
- Keep movement, title, maximize, tab selection, and remaining pane operations
  in `PaneActionRuntimeDispatch`.
- Preserve async close rollback and refocus order exactly.

#### `Ibudo/LocalControl/LocalControlEndpoint.swift`

- Create `Ibudo/LocalControl/LocalControlTerminalContextLifecycle.swift`.
- Move nvim and tmux registration, freshness, heartbeat, update, and unregister
  behavior together.
- Keep request decoding, authorization, endpoint routing, action dispatch, and
  context serialization in `LocalControlEndpoint`.
- Preserve source validation, identity generations, and stale-request rejection.

#### `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`

- Create `IbudoAppShell/Focus/FocusTransitionDiagnostics.swift`.
- Move trace projection and focus diagnostic mapping together.
- Create `IbudoAppShell/Focus/FocusResponderAdapter.swift`.
- Move responder classification and AppKit focus inspection together.
- Keep focus claims, capture/restore, pending realization, and transition order
  in `FocusTransitionCoordinator`.

#### `IbudoCommands/BuiltInActions.swift`

- Create `IbudoCommands/BuiltInActionRegistry.swift`.
- Move `ActionRegistry.builtIns(...)` overloads intact.
- Create `IbudoCommands/BuiltInActionHandlers.swift`.
- Move workspace, workspace-tab, and restore-diagnostic handler values intact.
- Create `IbudoCommands/BuiltInPaneActionDescriptors.swift`.
- Move pane descriptor families and their payload schemas together.
- Create `IbudoCommands/BuiltInFileActionDescriptors.swift`.
- Move file-preview, file-tree, and file-search descriptor families and their
  payload schemas together.
- Keep central descriptor ordering and the remaining action families in
  `BuiltInActions`.
- Only shared descriptor-construction helpers may become module-internal.

#### `IbudoCommands/LocalControl/LocalControlEnvelope.swift`

- Create `IbudoCommands/LocalControl/LocalControlProtocolModels.swift`.
- Move protocol, source, address, payload, intent, and request value declarations.
- Create `IbudoCommands/LocalControl/LocalControlDecoding.swift`.
- Move request/intent decoding, strict payload decoders, key validation, string
  bounds, and action-payload conversion together.
- Keep response encoding and configured JSON coders in
  `LocalControlEnvelope.swift`.
- Preserve strict-key rejection and all size/identity bounds exactly.

### Wave 3: Deep state-machine modules

These files must not be split through broad private-to-internal extensions.
Each extraction owns the relevant state and invariants behind a narrow internal
interface.

#### `Ibudo/SessionRestorePlanner.swift`

- Create `Ibudo/SessionRestoreRowDecoder.swift`.
- The decoder owns row ordering, payload/version decoding, identifier
  normalization, pane-context sanitation, layout validation, and decode warning
  production.
- It returns one internal decoded-session aggregate to `SessionRestorePlanner`.
- The planner retains recovery/default synthesis, workspace/tab projection,
  launch-candidate selection, focus selection, and final plan construction.
- Warning order and recovery fallback selection remain exact.

#### `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`

- Create `Ibudo/Git/GitFocusedRepoMutationCoordinator.swift`.
- The coordinator owns file, bulk, and commit mutation adapters plus pending
  mutation identity and duplicate-operation gating.
- It returns bounded mutation outcomes; `GitFocusedRepoRuntimeModel` remains the
  publisher of panel state, refresh state, inline failures, activity, and traces.
- Repository retargeting, cache reuse, draft retention, and refresh ordering
  remain exact.

#### `Ibudo/FileSearch/FileSearchRuntimeStore.swift`

- Create `Ibudo/FileSearch/FileSearchSnapshotReconciler.swift`.
- The reconciler owns active snapshot loads, identical-request coalescing,
  generation/token acceptance, cancellation, storage gates, rebuild handoff, and
  stale-result rejection.
- `FileSearchRuntimeStore` retains per-tab presentation, search tasks, selection,
  lifecycle, and diagnostic-action ownership.
- Published snapshot reuse and the recently stabilized startup behavior remain
  exact.

## Error Handling

No error is translated, swallowed, retried, or reordered differently by this
work. Error enums, diagnostic codes, recovery classifications, activity events,
and trace results remain unchanged.

New internal modules return existing result types where possible. A new internal
result value is allowed only when it hides implementation complexity and maps
losslessly to the existing observable result.

## Verification Strategy

### Per extraction

- Run SwiftLint against every changed and newly created production file.
- Confirm the original file and each new file have no `file_length` error.
- Confirm the extraction introduces no new lint rule finding.
- Run the smallest existing test selector that exercises the moved interface.
- Confirm protected files remain unchanged.
- Perform specification review followed by code-quality review before advancing.

### Per wave

- Run `just generate`.
- Run the focused Xcode or SwiftPM suites covering the wave.
- Run `just build-debug-app`.
- Run structured production lint comparison.
- Confirm `git diff --check` is empty.

### Final verification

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

`just lint` may remain nonzero because deferred lint debt is outside this scope.
Acceptance requires:

- zero production `file_length` errors;
- all 19 original files at or below 1,000 lines;
- no new production findings under other rules;
- no diff under `IbudoTests/**` or `SwiftPMTests/**`;
- the only `.swiftlint.yml` diff is `file_length.error: 1000`;
- the only `project.yml` diff is the approved `SessionRestoreRowDecoder.swift`
  unit-target membership entry;
- clean tracked and untracked whitespace checks;
- all required tests and builds passing.

## Stop Conditions

Stop and redesign an extraction if it requires any of the following:

- a test-file edit;
- a public interface change;
- broad access widening across mutable state;
- a new lint suppression;
- observable event, trace, warning, or descriptor reordering;
- changed actor isolation or capture lifetime;
- changed task scheduling, cancellation, or stale-result behavior;
- an invented seam with only one adapter and no locality gain;
- unrelated cleanup needed only to make the extraction compile.
