# Ibudo Composer 01 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `composer.01` by making composer drafts workspace-tab-owned and resolving the current composer target from the tab's last valid terminal-like pane.

**Architecture:** Keep composer state inside `WorkspaceTabRecord` and evolve the current placeholder into explicit draft and presentation values. Add pure target contracts in core and a pane-runtime resolver that projects terminal/SSH targets without sending text, invoking paste delivery, adding UI, or persisting drafts.

**Tech Stack:** Swift 6, SwiftPM model tests, existing XCTest session snapshot tests, Ibudo `WorkspaceTabStore`, `WorkspaceStore`, `PaneFocusReducer`, `TerminalPaneContext`, `SSHTerminalPaneContext`, XcodeGen `project.yml`, repo `just` recipes.

**Source Spec:** `docs/specs/2026-07-06-ibudo-composer-01-design.md`

---

## Repo Reconciliation

- Verified: the unstaged source spec is `docs/specs/2026-07-06-ibudo-composer-01-design.md` and maps to catalog task `composer.01: Composer Ownership Model`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` requires one composer draft per workspace tab, target resolution from focused pane rules, and no draft leakage across workspace tabs.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `composer.01` not started.
- Verified: `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` defines workspace-tab ownership of composer draft, focus state, and target selection from the last valid terminal-like pane.
- Verified: `docs/architecture-decisions/10-composer-and-paste-targeting-architecture.md` and `docs/architecture-decisions/17-composer-and-bottom-drawer-architecture.md` keep composer drafts session-only and exclude browser targets initially.
- Verified: `WorkspaceTabRecord` currently owns `composerState: ComposerTabState`; `ComposerTabState` currently stores only `draft: String` and `isExpanded: Bool`.
- Verified: `WorkspaceTabStore.updateComposerState(draft:isExpanded:for:)` is the existing composer mutation surface.
- Verified: `WorkspaceTabFocusState` already stores `focusedPaneContentID`, `lastFocusedTerminalLikePaneContentID`, and `focusHistory`.
- Verified: `PaneFocusReducer` updates `lastFocusedTerminalLikePaneContentID` only for `PaneKind.isTerminalLike` panes and prunes stale terminal-like focus.
- Verified: `PaneKind.isTerminalLike` is true only for `.terminal` and `.sshTerminal`.
- Verified: `TerminalPaneContext.effectiveCWD` is `reportedCWD ?? requestedCWD`; `SSHTerminalPaneContext` already exposes display label, title metadata, and optional remote cwd.
- Verified: `SessionWorkspaceTabPayloadV1` and `SessionWorkspaceTabPayloadV2` persist focus and sidebar state, not composer state.
- Verified: `SessionSnapshotProjectionTests.testProjectionDoesNotPersistComposerDraftOrMaximizedPane` already proves the placeholder composer draft is excluded from the normal session snapshot.
- Verified: SwiftPM test target membership is folder-based in `Package.swift`; adding SwiftPM tests under existing `SwiftPMTests/<TargetName>SwiftPMTests/` folders does not require `Package.swift`.
- Verified: XcodeGen production targets include source directories recursively; adding production Swift files under existing target folders does not require `project.yml`.
- Verified: creating a new component/XCTest file requires adding it to the explicit `IbudoComponentTests` source list in `project.yml` and running `just generate`. This plan prefers modifying existing `SessionSnapshotProjectionTests.swift` if XCTest coverage is needed.

## Local Command Policy

- Do not commit unless explicitly requested.
- Keep changes scoped to composer model, pure target resolution, focused tests, and completion docs.
- Use SwiftPM tests for pure model and resolver work.
- Run Swift/Xcode commands according to the repo instruction that these commands run outside sandboxed execution; use repo `just` recipes for Xcode workflows so shared DerivedData, serial flags, and `-enableCodeCoverage NO` are preserved.
- Run Xcode-focused checks with `just focused-test <scheme> <test-selector>` only if app/session XCTest behavior changes.
- Run `just generate` only if `project.yml` changes.
- Do not put reusable build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts created during verification.

## File / Ownership Map

- Create: `IbudoCore/Composer/ComposerContracts.swift`
  Preferred shape; adapt to an existing core folder if one is more appropriate. Owns shared composer draft, presentation, target, target capability, and unavailable-reason value types.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Owns `ComposerTabState` evolution while preserving compatibility initializer or computed accessors where they avoid mechanical churn.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns tab-level draft/presentation mutations and target projection entrypoints.
- Create: `IbudoPaneRuntime/WorkspaceTabs/ComposerTargetResolver.swift`
  Preferred shape; adapt to a `WorkspaceTabStore` extension if that better fits local organization. Owns pure resolver behavior.
- Test/Create: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests.swift`
  Proves exact target capability values, unavailable reason values, and draft helper semantics.
- Test/Create: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
  Proves tab-owned draft and drawer behavior, target resolution, stale target behavior, and cross-tab isolation.
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
  Extend existing workspace isolation coverage only as needed to prove selected workspaces expose their own selected tab composer state.
- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
  Extend existing projection coverage only as needed to prove the evolved composer draft and presentation values remain excluded from normal session snapshots.
- Do not modify by default: `IbudoCommands`, `IbudoAppShell`, `IbudoTerminalRuntime`, `IbudoStorage`, `project.yml`, `Package.swift`.
- Documentation closeout after implementation: `docs/specs/2026-07-06-ibudo-composer-01-completion.md` and the `composer.01` row in `docs/specs/2026-06-02-ibudo-task-completion.md`.

## Explicit Non-Goals

- Do not send text to terminal or SSH targets.
- Do not add a general paste-target service.
- Do not target browser input, native text input, file preview panes, Changes panes, captured panels, sidebars, or app text fields.
- Do not add snippet insertion, snippet sends, or command palette child flows.
- Do not add comment chips, image attachments, file chips, diff chips, send options, preview output, copy output, composer history, or persistent annotation models.
- Do not add composer action descriptors such as `composer.send`, `composer.copy_output`, `composer.choose_target`, or history actions.
- Do not add visible composer input UI, focus UI, target picker UI, close confirmation UI, or AppShell behavior unless compile fallout requires read-only projection plumbing.
- Do not add remote cwd tracking, SSH helper calls, terminal runtime calls, bracketed paste inspection, paste encoding, or terminal byte delivery.
- Do not persist or restore composer drafts across normal startup.
- Do not update the task-completion tracker until implementation and acceptance evidence are complete.

## Contract Values

Preferred shape; adapt names to existing repo conventions while preserving these observable values and behavior.

Draft state:

```text
ComposerDraft
  bodyText

ComposerPresentationState
  drawerState

ComposerDrawerState
  compact
  expanded
```

Draft helper behavior:

```text
hasAuthorContent == bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
renderableBodyText == bodyText
```

Target unavailable reasons:

```text
no_workspace_tab
no_terminal_like_target
stale_terminal_like_target
```

Initial valid pane kinds:

```text
terminal
sshTerminal
```

Initial target capabilities:

```text
acceptsText
acceptsPaste
needsTerminalPasteEncoding
canAppendReturn
canClearPendingInput
```

Capability matrix:

| Capability | Terminal | SSH terminal |
| --- | --- | --- |
| `acceptsText` | true | true |
| `acceptsPaste` | true | true |
| `needsTerminalPasteEncoding` | true | true |
| `canAppendReturn` | true | true |
| `canClearPendingInput` | false | false |

## Dangerous Operations And Persistence Boundaries

- This task must not add storage schema, migrations, session payload composer fields, restore planner composer draft hydration, or normal startup composer draft persistence.
- If implementation appears to require storage writes, deletion, migration, process shutdown, app-visible send behavior, or filesystem cleanup outside normal build artifacts, stop and replan.
- Missing workspace tabs or missing target panes must not mutate composer state.
- Failed or unavailable target resolution must return an explicit unavailable value and leave draft/presentation state unchanged.
- Evidence must prove normal session snapshots still exclude composer draft body text and drawer state.

## Observability

- No Activity Event is required for routine draft edits or target resolution.
- If implementation adds trace-only hooks, trace attributes must not include composer body text, selected text, terminal buffers, command output, credentials, token-like values, or full unbounded paths.
- Diagnostics are optional for this task; do not add user-visible notifications or activity-log rows.

## Task 1: Core Composer Contracts

**Goal:** Shared composer values can describe draft text, drawer presentation, target availability, target metadata, and target capabilities without importing pane runtime, app shell, storage, or terminal runtime code.

**Files / Ownership:**

- Create: `IbudoCore/Composer/ComposerContracts.swift`
- Test/Create: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests.swift`

**Contract Delta:**

- Add `ComposerDraft` with body text only.
- Add helper behavior that preserves body text exactly for rendering and trims only to answer whether author content exists.
- Add `ComposerPresentationState` with compact/expanded drawer state.
- Add target availability values that distinguish available targets from the exact unavailable reasons in Contract Values.
- Add `ComposerTarget` fields for workspace tab ID, pane content ID, pane index, pane kind, display name, optional local cwd, and capabilities.
- Add target capability values and the terminal/SSH capability matrix from Contract Values.
- Keep all values pure, `Equatable`, and `Sendable`; add `Codable` only if current local conventions require it for value contracts, not for persistence.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because the composer contracts do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests
```

- Expected passing evidence: exact unavailable reason raw values, capability raw values, capability matrix, body text preservation, whitespace-only emptiness, and no dependency from `IbudoCore` to `IbudoPaneRuntime`.

**Implementation Guidance:**

- Follow the existing small value-type style in `IbudoCore`.
- Do not model image attachments, comment chips, file chips, diff chips, send options, history, output preview, or target pinning.
- Do not include remote cwd in the required target contract. If an optional remote context field is added for an existing type-level fit, target resolution must not depend on it.

**Allowed Freedom:**

- The exact enum/type names may differ if tests preserve the observable contract values.
- `ComposerDrawerState` may be represented as an enum or a small presentation value if compact/expanded behavior stays explicit.

**Do Not Change:**

- Do not change `PaneKind`.
- Do not add command/action IDs.
- Do not import AppKit, SwiftUI, storage, terminal runtime, or pane runtime into `IbudoCore`.

**Replan If:**

- Existing core contracts already define composer target values that conflict with this shape.
- Supporting the target fields requires adding runtime dependencies to `IbudoCore`.

## Task 2: Tab-Owned Composer Draft And Presentation Mutations

**Goal:** Each workspace tab owns an explicit composer draft and drawer presentation state, with pure mutations that preserve existing tab/workspace isolation.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test/Create: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`

**Contract Delta:**

- Replace the placeholder draft string shape with explicit `ComposerDraft` and `ComposerPresentationState` inside `ComposerTabState`.
- Preserve the existing `ComposerTabState(draft:isExpanded:)` construction path or equivalent compatibility accessors until local callers and tests are migrated.
- Creating a workspace tab creates an empty composer draft and compact/default drawer presentation.
- Updating one tab's draft never changes another tab's draft.
- Updating one workspace's selected tab draft never changes another workspace's selected tab draft.
- Hiding, showing, compacting, or expanding presentation state preserves draft body text.
- Clearing/discarding the draft empties only body text and does not change target focus state.
- Missing tab mutations return no change or an explicit not-found result without mutating any tab.

**Required Evidence:**

- Before implementation, add SwiftPM tests that fail because explicit draft/presentation helpers and mutations do not exist.
- After implementation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests
```

- Expected passing evidence: initial empty draft, exact whitespace preservation, `hasAuthorContent` false for whitespace-only drafts, per-tab draft isolation, per-workspace selected-tab isolation, drawer state isolation, and draft preservation across presentation changes.

**Implementation Guidance:**

- Keep `WorkspaceTabRecord` as the authoritative owner.
- Prefer focused mutation methods over broad store rewrites. Preferred shape; adapt to local conventions:
  - update body text for a tab
  - clear body text for a tab
  - update drawer presentation for a tab
  - read current selected tab composer state
- Keep `updateComposerState(draft:isExpanded:for:)` as a compatibility wrapper if removing it creates unrelated churn.

**Allowed Freedom:**

- The implementation may keep old computed `draft` and `isExpanded` properties temporarily if that narrows the change while the new explicit model is authoritative.
- Test file placement may be folded into an existing `WorkspaceTabStoreSwiftPMTests+*.swift` file if a new file is not worthwhile.

**Do Not Change:**

- Do not change tab creation, selection, close policy, pane layout behavior, sidebar behavior, or terminal CWD inheritance except where composer tests require using those APIs.
- Do not add UI or command actions.
- Do not persist composer state.

**Replan If:**

- `WorkspaceTabStore` cannot evolve `ComposerTabState` without broad unrelated AppShell or storage rewrites.
- Existing callers rely on mutating composer and sidebar state through a shared path that would make focused composer mutations unsafe.

## Task 3: Pure Composer Target Resolution

**Goal:** The selected/current workspace tab can project an available composer target for its last valid terminal-like pane, or an explicit unavailable reason.

**Files / Ownership:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/ComposerTargetResolver.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test/Create: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`

**Contract Delta:**

- Resolve targets from product state, not AppKit first responder state.
- Resolver order:
  1. Read the active/current workspace tab or explicit tab ID.
  2. Read `WorkspaceTabFocusState.lastFocusedTerminalLikePaneContentID`.
  3. Validate that the ID exists in the same tab.
  4. Validate that the pane kind is `.terminal` or `.sshTerminal`.
  5. Return an available target.
  6. Otherwise return the matching unavailable reason.
- Available targets include workspace tab ID, pane content ID, pane display index, pane kind, effective title, local cwd for local terminals, and the capability matrix from Contract Values.
- Local terminal `localCWD` comes from `TerminalPaneContext.effectiveCWD` when available.
- SSH terminal targets are valid even when remote cwd is absent; do not add or require SSH remote cwd tracking.
- Focusing non-terminal panes does not retarget the composer away from the last valid terminal-like pane.
- Closing/pruning the last terminal-like pane follows existing focus pruning and returns unavailable if no valid terminal-like pane remains.
- Resolver never returns a pane from another workspace tab.

**Required Evidence:**

- Before implementation, add SwiftPM tests that fail because composer target resolution does not exist.
- After implementation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
```

- Expected passing evidence: focused local terminal target, focused SSH terminal target, non-terminal focus retaining last terminal-like target, non-terminal-only tab unavailable, stale terminal-like ID unavailable, closed target fallback or unavailable according to existing focus pruning, and no cross-tab target leakage.

**Implementation Guidance:**

- Reuse `PaneKind.isTerminalLike` and existing `PaneFocusReducer` behavior.
- Keep resolver pure: no terminal runtime registry calls, no SSH helper calls, no paste delivery, no AppKit focus lookup.
- Use `PaneContentRecord.effectiveTitle` for display name unless a smaller existing title projection is already used for similar targets.

**Allowed Freedom:**

- Resolver may be a standalone enum/function or a `WorkspaceTabStore` extension.
- Missing selected tab handling may be reachable only through an explicit optional tab resolver because `WorkspaceTabStore` normally always has a selected tab.

**Do Not Change:**

- Do not modify `PaneFocusReducer` unless tests expose a real mismatch with the existing pane focus contract.
- Do not add target pinning.
- Do not add target picker behavior.

**Replan If:**

- Existing focus pruning returns a different fallback than the spec assumes and changing it would affect non-composer behavior.
- Target display requires app-shell-only data that would couple pane runtime to UI modules.

## Task 4: Projection And Persistence Boundary

**Goal:** The evolved composer model remains session-only while exposing enough read-only state for future UI work.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Do not modify by default: `Ibudo/SessionPayloads.swift`, `Ibudo/SessionRestorePlanner.swift`, `IbudoStorage`

**Contract Delta:**

- Provide a read-only selected tab composer projection if Task 2 and Task 3 do not already expose one cleanly.
- Projection includes draft, presentation, and target availability.
- Normal session snapshot rows still exclude composer draft body text and drawer presentation state.
- Restore planning still creates default empty composer state through existing workspace tab construction.
- `restore_composer_draft` configuration remains future/crash-only policy only; this task does not implement crash recovery.

**Required Evidence:**

- Before implementation, update or add a focused projection test if the current test only covers the old placeholder fields.
- After implementation, run the smallest relevant checks:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests/testProjectionDoesNotPersistComposerDraftOrMaximizedPane
```

- Expected passing evidence: selected tab projection can be read without mutating state, and the session workspace tab payload does not contain composer body text, drawer state, or presentation field names.

**Implementation Guidance:**

- Prefer leaving `IbudoAppShell` untouched. If visible placeholder code no longer compiles, pass read-only model values through the smallest existing projection seam.
- Prefer modifying the existing `SessionSnapshotProjectionTests.swift` test instead of adding a new XCTest file.
- If a new XCTest file is unavoidable, update `project.yml`, run `just generate`, and include the generated `Ibudo.xcodeproj/project.pbxproj` change.

**Allowed Freedom:**

- If Task 2 and Task 3 already expose the needed read-only state from `WorkspaceTabStore`, no additional production projection code is required; the task is then test-only.

**Do Not Change:**

- Do not add composer fields to session payload structs, database rows, session restore planner payloads, or storage schema.
- Do not add close-confirmation behavior for unsent drafts.
- Do not add AppShell UI.

**Replan If:**

- The evolved composer model cannot be excluded from session snapshots without changing storage payload versioning.
- Xcode test membership changes reveal unrelated project generation churn.

## Task 5: Completion Documentation

**Goal:** After implementation evidence passes, record `composer.01` as complete without claiming downstream composer work.

**Files / Ownership:**

- Create: `docs/specs/2026-07-06-ibudo-composer-01-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion doc records the implementation summary, exact evidence commands, and any intentionally deferred scope from this plan.
- Task-completion tracker marks only `composer.01` complete and links the design spec, this plan, and the completion doc.
- Downstream tasks `composer.02`, `composer.03`, `composer.04`, `composer.05`, and future `storage-restore.04` remain not started unless separate completed work exists.

**Required Evidence:**

```sh
git diff --check -- docs/specs/2026-07-06-ibudo-composer-01-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

- Expected passing evidence: docs contain no AI attribution, no execution-option prompts, and no claims for out-of-scope send/UI/paste/persistence work.

**Implementation Guidance:**

- Keep the completion doc factual and evidence-based.
- Cite failing-before/passing-after evidence only if it was actually observed during implementation.

**Allowed Freedom:**

- The completion doc may be skipped until the implementation is actually complete. Do not update the tracker early.

**Do Not Change:**

- Do not mark downstream tasks complete.
- Do not edit catalog definitions unless implementation uncovers a spec/catalog contradiction that requires replanning.

**Replan If:**

- Acceptance evidence is incomplete or blocked by unrelated failing tests.
- Implementation expands into downstream composer behavior.

## Final Verification

Run acceptance-critical checks after all implementation tasks are complete:

```sh
swift test --filter IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests/testProjectionDoesNotPersistComposerDraftOrMaximizedPane
git diff --check -- IbudoCore IbudoPaneRuntime SwiftPMTests IbudoTests docs/specs docs/plans
if git diff -- IbudoStorage Ibudo/SessionPayloads.swift Ibudo/SessionRestorePlanner.swift project.yml Package.swift | rg -n "Composer|composer|draft|drawer|history|attachment|chip"; then
  echo "Unexpected composer persistence or build membership change found" >&2
  exit 1
fi
if git diff -- IbudoCore IbudoPaneRuntime IbudoCommands IbudoAppShell Ibudo IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift | rg -n "sendComposer|composer\\.send|ComposerSend|CopyComposer|chooseTarget|ComposerHistory|imageAttachments|commentChips|fileChips|diffChips|insertSnippet|Browser"; then
  echo "Unexpected downstream composer behavior found" >&2
  exit 1
fi
```

Acceptance evidence:

- SwiftPM core tests prove the draft, target, unavailable reason, and capability contracts.
- SwiftPM pane-runtime tests prove each workspace tab owns one composer draft, target resolution follows focused pane rules, and draft state does not leak across workspace tabs or workspaces.
- Session snapshot XCTest proves normal restart restore still excludes composer draft body and drawer presentation.
- Source scans show no storage composer persistence and no downstream send/UI/snippet/browser/chip/history behavior was added.
- Completion docs update only `composer.01`.

## Replan Triggers

- Implementing the target model requires AppShell/AppKit focus, terminal runtime calls, SSH helper calls, or paste delivery.
- Session-only composer state cannot be preserved without storage schema or payload changes.
- Existing focus pruning behavior contradicts the target fallback requirements and changing it would affect non-composer pane behavior.
- A visible composer UI, command action, target picker, send pipeline, or crash-recovery persistence becomes necessary to make tests pass.
- Repo evidence shows an existing composer contract that changes the file ownership map or invalidates the proposed value shapes.
