# Ibudo Composer 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `composer.02` by replacing the placeholder composer with a tab-owned bottom drawer that edits a plain-text draft and sends exact text to the current terminal or SSH terminal target through the terminal paste path.

**Architecture:** Extend the existing `composer.01` model with tab-owned visibility and inline send error state, keep draft and presentation state in `WorkspaceTabRecord`, and expose it to AppShell as a selected-tab projection. Add dedicated composer action descriptors in `IbudoCommands`, with runtime-backed store, paste, focus, refresh, result-channel, and observability wiring in `Ibudo`. Reuse `TerminalRuntimeRegistry.pasteText` for delivery and keep broader paste targeting, snippets, chips, target picking, history, preview, and persistence deferred.

**Tech Stack:** Swift 6, SwiftUI, narrow AppKit text-input interop, `IbudoCore`, `IbudoPaneRuntime`, `IbudoCommands`, `IbudoAppShell`, `IbudoTerminalRuntime`, SwiftPM tests, Xcode/`just` focused tests, XcodeGen `project.yml`.

**Source Spec:** `docs/specs/2026-07-06-ibudo-composer-02-design.md`

---

## Repo Reconciliation

- Verified: the unstaged source spec is `docs/specs/2026-07-06-ibudo-composer-02-design.md`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `composer.02` as basic composer input and dispatch to focused terminal or SSH target; `composer.03`, `.04`, and `.05` own paste targeting, snippets, chips, and richer composer features.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `composer.01` complete and `composer.02` not started.
- Verified: `docs/specs/2026-07-06-ibudo-composer-01-completion.md` says `composer.01` added pure composer contracts, tab-owned draft/presentation state, target resolution, and snapshot exclusion.
- Verified: `IbudoCore/Composer/ComposerContracts.swift` already defines `ComposerDraft`, `ComposerPresentationState`, `ComposerDrawerState`, `ComposerTargetAvailability`, `ComposerTarget`, and terminal-like capabilities.
- Verified: `ComposerPresentationState` currently stores `drawerState` only; drawer visibility and inline send error state are not yet tab-owned.
- Verified: `WorkspaceTabStore` exposes `selectedTabComposerProjection`, `selectedTabComposerTargetAvailability`, `updateComposerDraftBody`, `clearComposerDraftBody`, and `updateComposerPresentation`.
- Verified: `ComposerTargetResolver` resolves targets from `lastFocusedTerminalLikePaneContentID` and supports `.terminal` and `.sshTerminal`.
- Verified: `AppShellView` currently owns a local `@State composerPresented` and passes static `ComposerEmptyState.noTerminalTarget` into a placeholder `ComposerDrawerView`.
- Verified: `AppShellRouteContextProvider` has an `isComposerFocused` hook; `ActionContextDeriver` does not currently add `.composer` to active contexts.
- Verified: `ShortcutRouter` currently treats `cmd-return` as composer-owned before marked-text passthrough when `composerFocused` is true; this plan keeps Cmd-Return router-owned after marked-text gating, with the runtime dispatch result written back to the dispatch-start selected tab's composer presentation/error state. Focused Escape remains native/AppKit passthrough for now and does not hide or toggle the composer. Plain Return remains text-view-owned.
- Verified: `ActionCategory` has no `.composer` case, and `ActionRegistry.builtIns(...)` has no `ComposerActionHandlers` bundle.
- Verified: `ActionDispatcher.dispatch(...)` invokes `availabilityRejectionObserver` and returns `.unavailable` before the action handler when descriptor availability is `.unavailable` or `.hidden`; `composer.send` inline-error wiring must bridge that early return.
- Verified: `TerminalRuntimeRegistry.pasteText(_:to:)` preserves/restores the pasteboard and returns bounded `TerminalPasteDeliveryResult` cases with diagnostic codes.
- Verified: `TerminalRuntimeRegistry.focus` is guarded by live-ness, while `TerminalRuntimeRegistry.isRunning(_:)` is a separate running-state check.
- Verified: production targets in `project.yml` include source directories recursively for `Ibudo`, `IbudoAppShell`, `IbudoCommands`, `IbudoCore`, `IbudoPaneRuntime`, and `IbudoTerminalRuntime`.
- Verified: SwiftPM test target membership is path-based in `Package.swift`.
- Verified: `IbudoUnitTests` includes `IbudoTests` broadly except explicit excludes; `IbudoComponentTests` and `IbudoIntegrationTests` have explicit source lists in `project.yml`. `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift` is an `IbudoComponentTests` source and is excluded from `IbudoUnitTests`, not an `IbudoIntegrationTests` source. Creating a new component test file under `IbudoTests` requires adding it to `IbudoComponentTests` sources, adding it to `IbudoUnitTests` excludes, and running `just generate`.

## Local Command Policy

- Do not commit unless explicitly requested.
- Run SwiftPM and Xcode commands through the repo command policy. Use `just` recipes for Xcode checks so shared DerivedData, serial execution, and `-enableCodeCoverage NO` are preserved.
- Prefer SwiftPM tests for pure `IbudoCore`, `IbudoPaneRuntime`, `IbudoCommands`, and `IbudoTerminalRuntime` behavior.
- Use `just focused-test <scheme> <test-selector>` for app-shell, runtime wiring, session snapshot, and command-routing checks.
- Run `just generate` only if `project.yml` changes.
- Do not put reusable build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts created during verification.

## File / Ownership Map

- Modify: `IbudoCore/Composer/ComposerContracts.swift`
  Owns drawer visibility/presentation values and the bounded inline composer send error value shared outside AppShell.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Owns tab composer state and selected composer projection shape.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns tab-level draft, visibility, presentation, inline send error, and conditional-clear mutations.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/ComposerTargetResolver.swift`
  Owns target label inputs only if existing `ComposerTarget` fields are insufficient.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests.swift`
  Proves visibility defaults and draft emptiness semantics.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
  Proves visibility, presentation, target, and conditional-clear behavior.
- Modify: `IbudoTests/SessionSnapshotProjectionTests.swift`
  Proves normal session snapshots still exclude composer draft and presentation.
- Create: `IbudoCommands/Composer/ComposerActionHandlers.swift`
  Preferred shape; adapt to local command organization. Owns composer action handler contracts and pure action result mapping without importing pane runtime or terminal runtime.
- Modify: `IbudoCommands/ActionDescriptor.swift`
  Owns the `.composer` action category.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Owns `composer.toggle`, `composer.expand`, `composer.compact`, `composer.send`, and `composer.clear` descriptors.
- Modify: `IbudoCommands/ActionRegistry.swift`
  Owns `builtIns(composerActions:)` overloads.
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
  Owns `.composer` category mapping in the exhaustive Root Search category switch.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ComposerActionSwiftPMTests.swift`
  Proves pure composer action availability and dispatch semantics.
- Test/Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
  Proves descriptor IDs, contexts, payloads, side effects, and activity flags.
- Test/Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
  Proves composer rows appear only in intended contexts.
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`
  Proves composer focus and marked-text routing boundaries remain intact.
- Modify/Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`
  Preserve existing exact local paste evidence.
- Modify/Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySSHTests.swift`
  Proves SSH terminal panes use the same exact paste path.
- Create: `Ibudo/ComposerActionRuntimeHandlers.swift`
  Preferred shape; adapt to existing app runtime handler files. Owns store-backed composer action wiring, terminal paste adapter, focus restoration, shell refresh, and bounded send observability.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires composer actions into `ActionRegistry.builtIns(...)`, command palette context, AppShell closures, dispatch tracing, and post-dispatch refresh.
- Modify: `Ibudo/IbudoApp.swift`
  Passes composer projection, draft-edit, and composer dispatch closures into `MainWindowView`.
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
  Passes tab-scoped composer projection, draft-edit, and dispatch closures into native tab windows.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Refreshes shell projection for composer actions if those actions dispatch through this projection.
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
  Carries composer projection, draft-edit, and dispatch closures into `AppShellView`.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Owns selected-tab composer rendering, focus state hookup, draft-edit calls, inline error rendering from selected-tab projection, and action dispatch from the drawer.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  Replaces the placeholder drawer with the real composer surface, or delegates to a new drawer file.
- Create: `IbudoAppShell/AppChrome/ComposerTextView.swift`
  Preferred shape; owns the native plain-text AppKit bridge if SwiftUI `TextEditor` cannot meet keyboard and IME contracts.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  Replaces `ComposerEmptyState` with composer drawer display models if AppShell needs a view-facing model.
- Modify/Test: `IbudoTests/AppChromeDescriptorTests.swift`
  Proves target labels, unavailable copy, and send enabled/disabled model behavior.
- Modify/Test: existing runtime bootstrap component test files, preferably `IbudoTests/RuntimeLaunchBootstrapTests.swift` or a current `RuntimeLaunchBootstrapTests+*.swift` extension.
  Preferred component coverage location for runtime composer wiring.
- Create/Test only if existing files cannot hold focused coverage: `IbudoTests/RuntimeLaunchBootstrapComposerTests.swift`
  If created, add it to `IbudoComponentTests` sources, add it to `IbudoUnitTests` excludes, and run `just generate`.
- Modify/Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
  Proves UI model/action request behavior that does not need app-host runtime.
- Modify/Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
  Proves composer focus does not leak keys to terminal routing.
- Generated/config: `project.yml`
  Modify only if adding new Xcode test files or target membership changes.
- Documentation closeout after implementation: `docs/specs/2026-07-06-ibudo-composer-02-completion.md` and the `composer.02` row in `docs/specs/2026-06-02-ibudo-task-completion.md`.

## Explicit Non-Goals

- Do not add target picker, target pinning, broadcast send, per-target drafts, or target-choice persistence.
- Do not add a general `PasteTarget` service.
- Do not add snippet insertion, snippet sends through composer, snippet placeholder expansion, or changes to snippet paste semantics.
- Do not target browser input, native text input outside the composer, file preview panes, Changes panes, sidebars, settings, or command palette fields.
- Do not add file chips, diff chips, comment chips, image attachments, drag/drop import, preview, copy output, selected-text-only send, clear-before-paste, append-return options, history, recall, queues, model selectors, approval flows, or cloud handoff.
- Do not add storage schema, migrations, session payload composer fields, normal restart draft restore, crash recovery, or persistent composer drafts.
- Do not add bracketed-paste encoder work beyond the existing terminal runtime paste path.
- Do not update completion docs until implementation evidence exists.

## Contract Values

Action descriptors:

| Action ID | Context | Payload | Descriptor side effects | Behavior |
| --- | --- | --- | --- | --- |
| `composer.toggle` | `.workspaceTab` | empty | none | Show or hide selected tab composer; preserve draft and drawer size. |
| `composer.expand` | `.composer` | empty | none | Set selected tab drawer state to expanded; preserve draft and visibility. |
| `composer.compact` | `.composer` | empty | none | Set selected tab drawer state to compact; preserve draft and visibility. |
| `composer.send` | `.composer` | empty | `.mutatesExternalState` only | Paste exact selected-tab draft to current terminal-like target. |
| `composer.clear` | `.composer` | empty | none | Clear selected-tab draft body only. |

Target labels:

| Target | Label shape |
| --- | --- |
| Local terminal | `Terminal <pane index> - <title>` |
| SSH terminal | `SSH <pane index> - <title>` |
| Missing target | `No terminal target` |
| Stale target | `Target unavailable` |
| Missing tab | `No workspace tab` |

Send sequence:

```text
1. Resolve selected workspace tab at dispatch time.
2. Reject empty or whitespace-only body text.
3. Require an available ComposerTarget.
4. Snapshot body text, workspace tab ID, pane content ID, pane kind, and target label.
5. Paste exact body text through TerminalRuntimeRegistry.pasteText(_:to:).
6. On success, clear the inline send error and clear the draft by snapshotted workspace tab ID only if that tab still contains the submitted body, independent of current selection.
7. On unavailable or failed delivery, write the specific dispatch result reason to the snapshotted workspace tab's composer presentation/error state and preserve the draft.
8. Keep the drawer visible.
9. Restore focus only after explicitly confirming the target pane still exists in the snapshotted tab and `terminalRuntimeRegistry.isRunning(targetPaneID)` is true.
```

Dispatch availability bridge:

- `composer.send` has two unavailable paths: descriptor availability can reject before handler execution, and terminal paste delivery can return unavailable or failed from the handler.
- Both paths must write the same bounded inline error shape into the selected or snapshotted workspace tab composer presentation/error state, refresh visible shell state and command palette availability, and preserve draft text, drawer visibility, and drawer size.
- The bridge must use `ActionDispatcher.availabilityRejectionObserver` or a composer-specific dispatch wrapper scoped to `composer.send`.
- This bridge is not a broader toast system, generic action error UI, paste-target redesign, or terminal lifecycle redesign.

Toggle-open focus request:

- A successful `composer.toggle` from hidden to visible emits an ephemeral focus request nonce scoped to the toggled workspace tab.
- AppShell consumes that nonce once, after the drawer is visible and the composer text view is mounted, by making the composer text view first responder.
- Re-rendering or refreshing with the same nonce must not refocus after consumption.
- The nonce is not persisted, is not included in session snapshots, and is not emitted by visible-to-hidden toggle, expand, compact, send, clear, or draft edits.

Keyboard behavior:

| Input | Behavior |
| --- | --- |
| Return | Send when the composer text control has no marked text. |
| Shift-Return | Insert newline. |
| Option-Return | Insert newline. |
| Cmd-Return | Router-owned dispatch of `composer.send` after marked-text and overlay precedence checks. |
| Escape | Native/AppKit passthrough while composer is focused; it does not dispatch `composer.toggle` or hide the composer. |
| Editing/navigation/undo/selection | Stay in the composer text control. |

Plain Return remains text-view-owned. Cmd-Return is router-owned and must not rely on a text-view bridge behind a `.handled(.composer)` router decision. Focused Escape is intentionally not composer-owned for now. Router-dispatched `composer.send` must update the selected tab's composer presentation/error state through the runtime result channel so the drawer shows the specific inline reason while preserving draft text.

## Dangerous Operations And Persistence Boundaries

- Composer send writes to an external terminal surface. The only allowed delivery boundary is `TerminalRuntimeRegistry.pasteText(_:to:)`.
- The app must not clear a draft before paste delivery succeeds.
- Failed, unavailable, stale, missing, or off-main-thread send paths must preserve draft body, target state, drawer visibility, and drawer size; only bounded inline send error state may change.
- Pasteboard snapshot, write, paste binding, and restore failures must return failed/unavailable action results and preserve the draft.
- Re-dispatching `composer.send` after a success would paste again; the UI and runtime must not retry automatically.
- Composer-only actions must not schedule normal session persistence, mutate storage, update session payloads, or record durable local-control session mutations.
- If implementation appears to require a storage migration, restore planner composer hydration, process shutdown, deletion, or a new general paste-target abstraction, stop and replan.

## Observability

- Routine draft edits, visibility changes, expand/compact, and clear must not create Activity Events.
- `composer.send` success, unavailable, and failure must be visible through a narrowly scoped composer send recorder/span.
- `composer.send` must not rely on generic action trace/activity recording with an unsanitized `ActionContextSnapshot`.
- If existing dispatch code must pass through a generic action trace/activity hook, scrub the action context before that hook sees it, retaining only the bounded composer send fields listed here.
- Recorded composer send metadata may include action ID, result, diagnostic code, target pane kind, target pane ID, workspace tab ID, and target label class.
- Recorded composer send metadata must not include draft body text, clipboard contents, terminal output, environment values, credentials, token-like values, cwd, repoPath, `context.repo_path`, remoteContext, full target labels, pane titles, or full unbounded paths.

## Task 1: Tab-Owned Drawer Visibility And Send Error

**Goal:** The composer projection describes draft text, compact/expanded state, visibility, inline send error, and current target availability from the selected workspace tab.

**Files / Ownership:**

- Modify: `IbudoCore/Composer/ComposerContracts.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`

**Contract Delta:**

- Add tab-owned drawer visibility to composer presentation.
- Add tab-owned bounded inline send error state to composer presentation.
- Default new tabs to hidden and compact with an empty draft and no inline send error.
- Preserve existing compact/expanded semantics.
- Preserve `ComposerTabState(draft:isExpanded:)` compatibility while defaulting visibility to hidden.
- Add focused mutations for showing/hiding/toggling visibility or use `updateComposerPresentation` with a complete presentation value.
- Add focused mutations for setting and clearing inline send error state without changing draft text.
- Add conditional draft clearing for a submitted body using the snapshotted workspace tab ID.
- Switching workspace tabs exposes that tab's draft, visibility, drawer state, inline send error, and target availability.
- Normal session snapshots still exclude composer body text, visibility, drawer state, and inline send error.

**Required Evidence:**

Before implementation, add or update focused tests that fail because visibility and conditional clear do not exist. After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests.ComposerContractSwiftPMTests
swift test --filter WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests/testProjectionDoesNotPersistComposerDraftOrMaximizedPane
```

Expected passing evidence: default hidden/compact/no-error state, per-tab visibility and inline error isolation, draft preservation across show/hide/expand/compact, selected-tab switching, conditional clear only for matching submitted body in the snapshotted tab, and no composer fields in normal session payloads.

**Implementation Guidance:**

- Preferred shape; adapt to local conventions: add `isVisible: Bool` and a bounded optional send-error value to `ComposerPresentationState`.
- Keep `WorkspaceTabRecord` as the authoritative owner.
- Keep composer-only mutations from updating persisted tab metadata timestamps unless an existing local convention requires a timestamp for all in-memory store mutations.

**Allowed Freedom:**

- Visibility may be represented as a boolean or a small enum if tests preserve hidden/visible behavior.
- Inline send error may be a compact value type or display-safe enum if it preserves specific failed/unavailable reasons without unbounded payloads.
- Conditional clear may be a new store method or a narrowly scoped helper used by runtime-backed composer send.

**Do Not Change:**

- Do not change target resolver semantics beyond projection fields needed by this task.
- Do not add UI, actions, paste delivery, storage fields, or completion docs.

**Replan If:**

- Visibility cannot be added without storage schema changes.
- Existing callers require `ComposerPresentationState` to remain a single-field value with no compatible migration path.

## Task 2: Terminal Paste Boundary Coverage

**Goal:** Terminal runtime evidence proves local terminal and SSH terminal panes can receive exact composer text through the same paste boundary.

**Files / Ownership:**

- Modify/Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySSHTests.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift` only if focused SSH paste tests fail.

**Contract Delta:**

- `pasteText` delivers exact body text without adding Return.
- `pasteText` works after a running SSH terminal has been prepared through `prepareSSHTerminal`.
- Missing and non-running panes return existing unavailable results without pasteboard mutation.
- Pasteboard snapshot, write, paste binding, and restore failure behavior remains unchanged.

**Required Evidence:**

```sh
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistrySwiftPMTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistrySSHTests
```

Expected passing evidence: exact local paste, exact SSH paste, preserved pasteboard, no appended Return, and unchanged failure diagnostic codes.

**Implementation Guidance:**

- Use or extend existing recording adapters in terminal runtime tests.
- Prefer test-only adapter changes if production already supports SSH paste through shared entries.

**Allowed Freedom:**

- The SSH exact-paste test may live in `TerminalRuntimeRegistrySwiftPMTests` if it reuses more support there.

**Do Not Change:**

- Do not add a composer-specific terminal runtime API.
- Do not change pasteboard restoration semantics.

**Replan If:**

- SSH panes cannot be represented in `TerminalRuntimeRegistry` without changing terminal lifecycle contracts.

## Task 3: Composer Action Catalog And Pure Semantics

**Goal:** `IbudoCommands` exposes dedicated composer actions with pure availability and dispatch contracts, independent of pane runtime, app shell, terminal runtime, snippets, and storage.

**Files / Ownership:**

- Create: `IbudoCommands/Composer/ComposerActionHandlers.swift`
- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/ActionRegistry.swift`
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Test/Create: `SwiftPMTests/IbudoCommandsSwiftPMTests/ComposerActionSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`

**Contract Delta:**

- Add `.composer` action category.
- Add descriptors for exactly the five action IDs in Contract Values.
- Keep all composer action payload schemas empty.
- Mark `composer.send` with `.mutatesExternalState` and not `.mutatesSession`.
- Keep `composer.toggle`, `composer.expand`, `composer.compact`, and `composer.clear` descriptor side effects empty.
- Map `.composer` in `ActionRootSearchSource`'s exhaustive category switch.
- Provide `.unavailable` default handlers with diagnostic code `missing_composer_runtime`.
- `composer.toggle` is available in `.workspaceTab` when a workspace tab exists.
- `composer.expand`, `composer.compact`, `composer.send`, and `composer.clear` are composer-scoped.
- `composer.send` availability depends only on selected-tab draft content and selected-tab target availability.
- Do not probe terminal runtime or mutate pasteboard while computing `composer.send` availability.
- Runtime paste unavailable/failed results are mapped during dispatch, preserve the draft, and surface diagnostics through tab-owned inline send error state.
- A successful send clears only the submitted draft for the snapshotted workspace tab and keeps the drawer visible.
- Failed or unavailable send preserves draft, drawer visibility, and drawer size while updating only bounded inline send error state.
- Composer action tests prove no composer-scoped snippet insertion or composer snippet-send action is added, while existing `snippet.*` descriptors remain registered and unchanged.
- Composer action tests prove no target picker action, preview action, copy-output action, or history action is registered.
- Do not make `recordsActivity` or any generic action activity flag the observability mechanism for `composer.send`; runtime observability is composer-specific and bounded.

**Required Evidence:**

Before implementation, add focused SwiftPM tests that fail because composer descriptors and handler contracts are missing. After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests.ComposerActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
```

Expected passing evidence: descriptor contexts, empty payloads, side effects, no generic activity-recording flag for `composer.send`, default unavailable runtime, pure send availability, Root Search composer rows/category mapping, exact result mapping, draft preservation and specific inline error state on failures, existing `snippet.*` descriptors still present, and excluded composer action IDs absent from the registry.

**Implementation Guidance:**

- Keep `IbudoCommands` dependent only on `IbudoCore`.
- Preferred shape; adapt to command conventions: define small command-layer state/result types that contain `WorkspaceTabID`, `ComposerDraft`, `ComposerPresentationState`, and `ComposerTargetAvailability`, plus injected closures for reading state, updating presentation, updating body, conditionally clearing body, delivering text, focusing target, and refreshing shell state.
- Define a command-layer paste result adapter instead of importing `IbudoTerminalRuntime`.

**Allowed Freedom:**

- Handler closure names and helper type names may differ if the observable action contract stays intact.
- Command-layer helper type names may mention observability only to pass bounded send outcomes to the runtime recorder; they must not opt `composer.send` into generic action context recording.

**Do Not Change:**

- Do not modify snippet action handlers or snippet descriptors.
- Do not add a general paste-target abstraction.
- Do not add non-empty payloads or target picker payloads.

**Replan If:**

- Composer actions cannot be modeled without adding `IbudoPaneRuntime` or `IbudoTerminalRuntime` dependencies to `IbudoCommands`.

## Task 4: Runtime Wiring, Send Delivery, Focus, And Observability

**Goal:** App runtime wires composer actions to the selected workspace tab store, terminal paste registry, focus restoration, shell refresh, command palette refresh, and bounded send observability.

**Files / Ownership:**

- Create: `Ibudo/ComposerActionRuntimeHandlers.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift` only if composer actions dispatch through this projection.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift` or an existing `IbudoTests/RuntimeLaunchBootstrapTests+*.swift` component file.
- Create/Test only if existing files cannot hold focused coverage: `IbudoTests/RuntimeLaunchBootstrapComposerTests.swift`
- Modify: `project.yml` only if creating `IbudoTests/RuntimeLaunchBootstrapComposerTests.swift`; add it to `IbudoComponentTests` sources and `IbudoUnitTests` excludes, then run `just generate`.

**Contract Delta:**

- Register runtime-backed `ComposerActionHandlers` in `ActionRegistry.builtIns(...)`.
- Resolve the active window/workspace owner from `ActionContextSnapshot` only as routing context; do not use `openedContext` or any stale action context snapshot to choose the sending tab, body, or target.
- Resolve composer send state from the live selected workspace tab for that owner at actual dispatch time.
- Snapshot the live selected tab's current body text, target availability, workspace tab ID, pane content ID, pane kind, and target label immediately before delivery.
- If the action context owner and live selected tab cannot be reconciled, prefer the live selected tab for that owner when it is available; otherwise refuse or re-resolve with a bounded inline unavailable error instead of sending from stale context.
- Map `TerminalPasteDeliveryResult.delivered` to composer send success.
- Map `TerminalPasteDeliveryResult.unavailable` and `.failed` inside dispatch to composer action unavailable/failed results with existing diagnostic codes.
- Do not probe terminal runtime or mutate pasteboard during availability calculation.
- Bridge `composer.send` descriptor availability rejection through `ActionDispatcher.availabilityRejectionObserver` or a composer-specific dispatch wrapper so early `.unavailable` returns cannot bypass inline error handling.
- The availability-rejection bridge resolves the selected or snapshotted workspace tab from dispatch context, writes bounded inline send error state to that tab's composer presentation/error state, refreshes AppShell projection and command palette results, and preserves draft text, drawer visibility, and drawer size.
- On successful send, clear the draft by snapshotted workspace tab ID only when that tab's draft still matches the submitted body, independent of current selection.
- On successful send, clear any inline send error for the snapshotted workspace tab.
- On unavailable or failed send, write the specific dispatch result reason into the snapshotted workspace tab's composer presentation/error state and preserve the draft text.
- Keep drawer visibility true after successful send.
- Restore focus after successful send and after hiding only when the target pane still exists in the snapshotted workspace tab and `terminalRuntimeRegistry.isRunning(targetPaneID)` is true, then call `TerminalRuntimeRegistry.focus`.
- Do not rely on `TerminalRuntimeRegistry.focus` live-ness guards as the running-state check; a live but non-running target must not receive focus restoration.
- On successful `composer.toggle` from hidden to visible, publish an ephemeral composer focus request nonce for the toggled workspace tab.
- Do not publish a focus request nonce on visible-to-hidden toggle, expand, compact, send, clear, draft edits, or failed/unavailable toggle dispatch.
- Refresh AppShell projection and command palette results after toggle, expand, compact, send, and clear.
- Do not notify session persistence as a durable session mutation for composer-only actions.
- Record bounded composer-specific send trace/activity evidence for success, unavailable, and failure paths without body text, clipboard contents, terminal output, environment values, cwd, repoPath, `context.repo_path`, remoteContext, full target labels, or pane titles.
- Do not pass `composer.send` through generic action trace/activity recording with an unsanitized `ActionContextSnapshot`.
- If generic dispatch tracing is unavoidable for `composer.send`, explicitly scrub its context before span attributes or Activity Events are built, retaining only action ID, result, diagnostic code, target pane kind, target pane ID, workspace tab ID, and target label class.

**Required Evidence:**

Before implementation, add focused component tests that fail because runtime-backed composer actions are not wired. After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionPersistenceCoordinatorTests
```

Expected passing evidence: local terminal exact send, SSH terminal exact send or automated `.sshTerminal` paste-path proof, failed runtime paste preserves draft and writes a specific inline composer error, unavailable runtime paste preserves draft and writes a specific inline composer error, `ActionDispatcher`-level `composer.send` availability rejection preserves draft/drawer state and writes a bounded inline composer error through the observer or wrapper, successful send clears only matching draft and inline error in the snapshotted tab, drawer remains visible, hidden-to-visible toggle emits one consumable focus request nonce, terminal focus restoration is requested only after pane-existence and `isRunning` checks pass, live but non-running targets do not receive focus restoration after send or hide, shell projection refreshes, command palette rows refresh, session persistence is not scheduled by composer-only mutations, and composer send observability records no draft body, clipboard, terminal output, environment values, cwd, repoPath, `context.repo_path`, remoteContext, full target labels, or pane titles.
Focused command-palette evidence must cover a palette opened with stale `openedContext`, then a workspace-tab selection change before dispatch: `composer.send` must send the live selected tab's current body/target, or show an inline unavailable error if reconciliation fails; it must not send the stale tab body or stale target captured when the palette opened.

**Implementation Guidance:**

- Follow `WorkspaceTabActionHandlers.storeBacked` and `PaneActionHandlers.storeBacked` for app-target runtime wiring.
- Reuse `terminalRuntimeRegistry.pasteText(body, to: target.paneContentID)` directly.
- Prefer a local helper for composer send diagnostic mapping; do not reuse `SnippetTerminalPasteResult` or change snippet behavior.
- Keep runtime paste result mapping in dispatch, after draft and selected-tab target availability pass.
- Prefer `ActionDispatcher.availabilityRejectionObserver` for the availability bridge if it can be scoped to `composer.send`; otherwise wrap composer UI and shortcut dispatch so every `composer.send` result path is normalized before post-dispatch refresh.
- Prefer an existing runtime bootstrap component test file with a clear composer section. If a new component test file is still created, add it to `project.yml` as described above, run `just generate`, and use its focused selector in place of `IbudoComponentTests/RuntimeLaunchBootstrapTests`.

**Allowed Freedom:**

- Prefer a composer-specific runtime recorder/span that receives only bounded send metadata.
- The focus request nonce may live in runtime shell projection, a composer presentation adjunct, or a view model, provided it is ephemeral, tab-scoped, and consumed once.
- Existing failed/unavailable Activity Events may be reused only if `composer.send` passes a scrubbed composer context to that recorder; the unsanitized generic action context is not allowed for send observability.
- Do not use descriptor-driven `recordsActivity` for `composer.send` unless the implementation first proves the generic recorder receives only scrubbed composer send context.

**Do Not Change:**

- Do not change terminal lifecycle, SSH pane creation, snippet paste, local control mutation rules, or session restore behavior outside composer action wiring.

**Replan If:**

- Focus restoration requires a new focus service outside `TerminalRuntimeRegistry`.
- Passing composer-only action dispatch through existing observers would schedule normal session persistence.
- `composer.send` availability rejection cannot be observed or wrapped without adding a broad action error system.

## Task 5: AppShell Composer Drawer And Text Input

**Goal:** The visible AppShell drawer is a real focusable plain-text composer bound to the selected workspace tab projection.

**Files / Ownership:**

- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Create: `IbudoAppShell/AppChrome/ComposerTextView.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeStyle.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Modify/Test: `IbudoTests/AppChromeDescriptorTests.swift`
- Modify/Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

**Contract Delta:**

- Remove local `@State composerPresented` as the source of truth.
- Render the composer only when the selected tab projection says it is visible.
- Reserve pane canvas space only while the selected tab composer is visible.
- Show target/status row with target label or unavailable reason, compact/expand control, and close control.
- Show a plain multiline text input bound to `ComposerDraft.bodyText`.
- Thread the edit path from `IbudoApp` and `NativeWorkspaceTabWindowFactory` through `MainWindowView` to `AppShellView` and the composer text view.
- Composer text edits call active-tab `WorkspaceTabStore.updateComposerDraftBody`, refresh visible composer/send availability as needed, clear inline errors, and do not schedule persistence.
- Use whitespace trimming only to enable/disable Send; preserve `bodyText` exactly for display and delivery.
- Plain Return in the composer text control dispatches `composer.send` only when no marked text exists.
- Plain Return with marked text stays in native text input and must not dispatch `composer.send`.
- Shift-Return and Option-Return insert literal newlines into the draft and must not dispatch `composer.send`.
- Newline insertion paths preserve exact `bodyText` for composer display and eventual delivery, including interior and trailing newlines.
- Route close through `composer.toggle`, expand through `composer.expand`, compact through `composer.compact`, clear through `composer.clear`, and send through `composer.send` via `ActionDispatcher`.
- Show inline unavailable/failure text from the selected-tab composer presentation/error state and clear it on edit or successful send.
- Keep successful send drawer open and clear the input.
- Accept the ephemeral toggle-open focus request nonce from runtime projection and pass it to the composer text view.
- Consume each focus request nonce once only after the selected-tab drawer is visible and the composer text view exists; the consumed request makes the composer text view first responder.
- After toggle-open focus consumption, `AppShellRouteContextProvider.isComposerFocused` reports true because the composer text view or composer-owned control owns focus.
- Do not refocus on unrelated projection refreshes or after the nonce has been consumed, and do not persist the nonce.
- Bind AppShell route composer focus only while the composer text control or composer-owned controls own focus.
- Ensure text input, navigation, undo/redo, and selection stay in the composer control and do not leak to terminal passthrough.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppChromeDescriptorTests
just focused-test IbudoComponentTests IbudoComponentTests/AppShellWorkspaceTabIntegrationTests
```

Expected passing evidence: label model outputs, send enabled/disabled model, active-tab draft edits reach `WorkspaceTabStore.updateComposerDraftBody` without persistence scheduling, exact close/expand/compact/clear/send action requests from UI controls, selected-tab composer model and inline error switching, hidden drawer reserves no space, visible drawer reserves space, toggle-open consumes the focus request after drawer appearance, the composer text view owns first responder after toggle-open, `isComposerFocused` is true after toggle-open focus consumption and false after hide or blur, focus hook toggles with composer controls, and inline failures clear on edit while preserving draft text.
Focused text-control evidence must show plain Return dispatching `composer.send` only when no marked text exists, marked-text Return staying with native input, Shift-Return and Option-Return inserting literal newlines, and those newline paths preserving exact body text for both displayed draft content and delivery.

**Implementation Guidance:**

- Use a native AppKit text view wrapped for SwiftUI if `TextEditor` cannot satisfy Return, Shift-Return, Option-Return, undo, soft wrapping, and marked-text checks. Cmd-Return remains router-owned in Task 6; focused Escape remains native/AppKit passthrough and does not hide or toggle the composer.
- Disable smart substitutions that can alter authored command text.
- Keep send enabled state derived from draft emptiness plus selected-tab target availability only.
- Use existing AppShell visual style, `IconActionButton`/SF Symbols where appropriate, and avoid adding explanatory in-app text.
- Preferred drawer heights; adapt visually to existing chrome: compact remains close to the current composer height, expanded is taller but bounded by the window.
- Treat the focus request nonce as an ephemeral view input, not as the source of drawer visibility.

**Allowed Freedom:**

- `ComposerDrawerView` may stay in `AppShellRegions.swift` or move to a dedicated file if that keeps the view readable.
- AppShell may receive either `WorkspaceTabComposerProjection?` directly or a view-specific model produced by app/runtime code.

**Do Not Change:**

- Do not redesign the workspace tab strip, status bar, right sidebar, Bonsplit pane layout, snippets panel, SSH picker, or command palette.
- Do not add target picker UI or target click behavior beyond disabled/non-interactive target display.

**Replan If:**

- Native text input cannot be verified without changing the global shortcut monitor or terminal host key-equivalent policy.

## Task 6: Composer Keyboard Routing And Root Search Context

**Goal:** Composer actions are discoverable and keyboard behavior respects composer focus, native text input safety, marked text, command palette overlays, and terminal passthrough.

**Files / Ownership:**

- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `IbudoCommands/ActionContextDeriver.swift` or `Ibudo/RuntimeLaunchBootstrap.swift` Root Search context creation.
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Modify: `IbudoCommands/ShortcutRouter.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
- Modify/Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Modify/Test: `IbudoTests/AppShortcutMonitorTests.swift`

**Contract Delta:**

- While composer owns focus, active contexts include `.composer`, `.workspaceTab`, and `.workspace`.
- `composer.toggle` appears from normal workspace-tab context.
- `composer.expand`, `composer.compact`, `composer.send`, and `composer.clear` appear only when composer context is active and their availability allows them.
- Root Search maps `.composer` in its exhaustive category switch and displays composer rows in the intended contexts.
- Cmd-Return does not leak to terminal while composer is focused.
- Cmd-Return uses the router-owned path: `ShortcutRouter` dispatches `composer.send` only when no marked text is active, with modal and command-palette precedence preserved.
- Router-dispatched `composer.send` must use the Task 4 availability-rejection bridge and result channel so early `.unavailable`, handler `.unavailable`, and handler `.failed` results all write bounded inline error state into the selected or snapshotted tab's composer presentation/error state, refresh shell state, and preserve draft text, drawer visibility, and drawer size.
- Do not rely on a composer text-view bridge for Cmd-Return after `ShortcutRouter` has already returned `.handled(.composer)`.
- Plain Return remains text-view-owned.
- Plain text input remains AppKit/native text input for the composer control.
- IME marked text prevents send shortcuts from firing; focused Escape remains native/AppKit passthrough and does not hide the composer.
- Command palette and modal overlays keep their existing priority over Escape.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests/testLeaderFollowUpAfterComposerTakeoverStaysWithComposer
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests/testComposerFocusedMarkedTextStaysWithNativeInput
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
```

Expected passing evidence includes composer Root Search rows and category mapping, router-owned Cmd-Return behavior, marked text preventing send, focused Escape not hiding or toggling the composer, `ActionDispatcher`-level availability rejection from Cmd-Return showing the inline composer error while preserving draft/drawer state, failed or unavailable Cmd-Return send showing the inline composer error while preserving draft text, and no expectation that a `.handled(.composer)` shortcut is later handled by the text view. Preferred test selector names; adapt to final test names if existing files use different names.

**Implementation Guidance:**

- Prefer making Root Search context construction aware of composer focus rather than broadening all action contexts.
- Keep existing command palette and modal precedence.
- `ShortcutRouter` is the owner for Cmd-Return; it dispatches `composer.send` after marked-text checks, and the Task 4 observer/wrapper plus runtime result path updates selected-tab composer error state for availability-rejected, failed, or unavailable sends. Focused Escape remains native/AppKit passthrough and must not dispatch `composer.toggle`.

**Allowed Freedom:**

- Composer context may be appended in `AppShellRouteContextProvider.activeContexts` or in command palette Root Search context creation, provided both shortcuts and Root Search observe the same active-context semantics.

**Do Not Change:**

- Do not change leader shortcut behavior outside composer takeover/cancellation cases.
- Do not change terminal passthrough for non-composer focus.

**Replan If:**

- Making `.composer` active conflicts with existing keymap overlap rules for `.workspaceTab` or `.workspace`.

## Task 7: Runtime Acceptance And Scope Guardrails

**Goal:** End-to-end focused evidence proves the catalog acceptance criteria and the spec's excluded work remains absent.

**Files / Ownership:**

- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift` or an existing `IbudoTests/RuntimeLaunchBootstrapTests+*.swift` component file.
- Create/Test only if existing files cannot hold focused coverage: `IbudoTests/RuntimeLaunchBootstrapComposerTests.swift`
- Modify/Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- Modify/Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Modify: `project.yml` only if new Xcode test files were created; new component files under `IbudoTests` must be added to `IbudoComponentTests` sources and `IbudoUnitTests` excludes before running `just generate`.

**Contract Delta:**

- Composer opens and focuses from `composer.toggle`.
- Toggle-open focus is proven by one-shot focus request consumption, composer text view first-responder ownership, and `isComposerFocused` becoming true after the drawer appears.
- Drawer close, expand, compact, clear, and send use their composer action IDs.
- Local terminal pane receives exact composer text.
- SSH terminal pane receives exact composer text through the terminal runtime path, or runtime tests prove the `.sshTerminal` paste path when app-host SSH surface setup is unavailable.
- Focus restoration after successful send or hide happens only when the target pane still exists and `terminalRuntimeRegistry.isRunning(targetPaneID)` is true.
- A live but non-running terminal target does not receive focus restoration.
- Non-terminal focus does not retarget away from the last valid terminal-like pane.
- Missing or stale terminal targets show a clear unavailable state and disabled send.
- `composer.send` availability rejection before handler execution shows a bounded inline composer error, refreshes shell state, and preserves draft/drawer state.
- Command-palette dispatch opened with stale `openedContext` after workspace-tab selection changes uses the live selected tab's current composer body/target, or refuses with a bounded inline unavailable error; it never sends stale context body or target.
- Failed or unavailable Cmd-Return send shows the inline composer error and preserves the draft.
- Plain Return in the composer text control dispatches `composer.send` only when no marked text exists.
- Shift-Return and Option-Return insert literal newlines, and those newline paths preserve exact body text for display and delivery.
- Keyboard behavior does not conflict with terminal input.
- Activity/trace evidence for composer send is bounded and excludes draft body, clipboard, terminal output, environment values, cwd, repoPath, `context.repo_path`, remoteContext, full target labels, and pane titles.
- Scope scans prove `.02` did not add deferred features.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/AppShellWorkspaceTabIntegrationTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
rg -n "composer\\.(copy_output|preview|choose_target|history)|ComposerHistory|composer_history|PasteTarget|target picker|attachment|chip|selected_text|append_return" Ibudo IbudoCore IbudoCommands IbudoPaneRuntime IbudoAppShell IbudoTerminalRuntime IbudoTests SwiftPMTests project.yml
rg -n "composerDraft|composerState|drawerState|isVisible|ComposerPresentationState" IbudoStorage Ibudo/Session* IbudoTests/Session* SwiftPMTests/IbudoStorageSwiftPMTests
```

Expected passing evidence: focused tests pass, toggle-open focus request is consumed once with the composer text view as first responder and `isComposerFocused` true, command-palette stale `openedContext` selection-change dispatch uses the live selected tab or refuses inline without stale sends, plain Return/Shift-Return/Option-Return text-control behavior is proven with marked-text safety and exact newline preservation, availability-rejected, failed, or unavailable Cmd-Return send preserves draft/drawer state and shows the inline specific reason, first source scan has no production/test/config hits for deferred features except intentional negative assertions, and second scan shows no storage/session persistence additions beyond existing session snapshot tests and in-memory composer contracts.

**Implementation Guidance:**

- Keep runtime acceptance automated where practical; manual app smoke evidence can supplement but should not replace automated exact-send tests.
- If a source scan reports expected negative test assertions, keep the assertion and mention it in completion evidence.

**Allowed Freedom:**

- If component test selectors are split across files, run the smallest set that proves every acceptance criterion.
- If runtime composer coverage was placed in a new `RuntimeLaunchBootstrapComposerTests` class, run `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapComposerTests` instead of the existing `RuntimeLaunchBootstrapTests` selector.

**Do Not Change:**

- Do not broaden this task into `composer.03` paste routing or target selection.

**Replan If:**

- Acceptance requires target selection, snippets, native input targeting, browser input targeting, or persistence to pass.

## Task 8: Completion Documentation

**Goal:** Implementation evidence is recorded only for `composer.02`.

**Files / Ownership:**

- Create: `docs/specs/2026-07-06-ibudo-composer-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Add completion evidence for implemented `composer.02` scope.
- Mark only `composer.02` complete in the task completion table.
- Include verification commands and results actually run.
- Include deferred scope matching this plan's non-goals.

**Required Evidence:**

```sh
git diff -- docs/specs/2026-07-06-ibudo-composer-02-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

Expected passing evidence: docs mention only `composer.02` completion and do not mark `composer.03`, `.04`, or `.05` complete.

**Implementation Guidance:**

- Follow the concise structure used by `docs/specs/2026-07-06-ibudo-composer-01-completion.md`.

**Allowed Freedom:**

- Completion docs may include focused manual runtime notes if app-host SSH runtime is unavailable but automated SSH paste-path tests pass.

**Do Not Change:**

- Do not edit unrelated task rows or future composer specs.

**Replan If:**

- Required acceptance evidence is incomplete or contradicted by runtime behavior.

## Final Verification

Run the smallest set that covers all acceptance-critical surfaces after tasks pass locally:

```sh
swift test --filter IbudoCoreSwiftPMTests.ComposerContractSwiftPMTests
swift test --filter WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ComposerActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistrySwiftPMTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistrySSHTests
just focused-test IbudoUnitTests IbudoUnitTests/AppChromeDescriptorTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests/testProjectionDoesNotPersistComposerDraftOrMaximizedPane
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/AppShellWorkspaceTabIntegrationTests
git diff --check
```

If `project.yml` changed:

```sh
just generate
git diff -- Ibudo.xcodeproj project.yml
```

Scope scans:

```sh
rg -n "composer\\.(copy_output|preview|choose_target|history)|ComposerHistory|composer_history|PasteTarget|target picker|attachment|chip|selected_text|append_return" Ibudo IbudoCore IbudoCommands IbudoPaneRuntime IbudoAppShell IbudoTerminalRuntime IbudoTests SwiftPMTests project.yml
rg -n "composerDraft|composerState|drawerState|isVisible|ComposerPresentationState" IbudoStorage Ibudo/Session* IbudoTests/Session* SwiftPMTests/IbudoStorageSwiftPMTests
```

Completion requires evidence that:

- Composer opens and focuses predictably.
- Toggle-open focus is implemented through a one-shot focus request nonce with evidence that the composer text view owns first responder and `isComposerFocused` is true after the drawer appears.
- Exact text sends to local terminal and SSH terminal targets through `TerminalRuntimeRegistry.pasteText`.
- Non-terminal, missing, stale, and failed targets preserve drafts and surface clear unavailable/failure states.
- `composer.send` availability rejections returned by `ActionDispatcher` before handler execution write bounded inline composer errors, refresh shell state, and preserve draft/drawer state.
- Command-palette dispatch opened with stale `openedContext` after workspace-tab selection changes uses the live selected tab's current composer body/target, or refuses with a bounded inline unavailable error; it does not send stale context body or target.
- Failed or unavailable Cmd-Return send shows the inline composer error through selected-tab presentation state and preserves draft text.
- Plain Return in the composer text control dispatches `composer.send` only when no marked text exists; marked-text Return stays with native input.
- Shift-Return and Option-Return insert literal newlines and preserve exact body text for displayed draft content and delivery, including trailing newlines.
- Successful send clears only the submitted body in the snapshotted workspace tab and keeps the drawer open.
- Focus restoration after send or explicit hide is gated by explicit pane existence plus `TerminalRuntimeRegistry.isRunning`, with evidence that live but non-running targets are skipped.
- Keyboard behavior does not conflict with terminal input or IME marked text.
- Normal session restore still excludes composer body and presentation.
- Composer send observability is bounded and does not log message body, clipboard contents, terminal output, environment values, secrets, cwd, repoPath, `context.repo_path`, remoteContext, full target labels, or pane titles.
- Deferred features remain absent from production, test, and configuration paths except explicit negative assertions.
