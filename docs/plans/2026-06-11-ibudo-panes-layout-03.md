# Ibudo Panes Layout 03 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make pane content records the authoritative unit for focus, lifecycle, terminal-like context, and action-context projection.

**Architecture:** Extend `IbudoPaneRuntime` with pure focus and lifecycle operations, then let `IbudoAppShell` translate Bonsplit focus into those runtime operations. Keep Bonsplit as layout mechanics only; keep real terminal/browser/file runtimes, user-facing pane commands, persistence, and restore out of scope.

**Tech Stack:** Swift, XCTest, SwiftUI/AppKit shell boundary, Bonsplit 1.1.1, existing `IbudoCommands` action context, existing runtime trace infrastructure.

---

## Constraints

- Do not commit. The project instructions say commits require explicit user request.
- Use TDD: write the focused failing test, run it, implement the smallest code, rerun.
- Keep changes scoped to `panes-layout.03`.
- Do not add real terminal, SSH, browser, file preview, Changes, storage restore, or broad pane operation actions.
- Subagents that write code or check spec adherence must use GPT-5.5 with Medium reasoning.
- Code review subagents must use GPT-5.5 with High reasoning and load `review-code-changes`.

## Files

Create:

- `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
- `IbudoPaneRuntime/WorkspaceTabs/PaneContentLifecycleModels.swift`
- `IbudoTests/PaneRuntime/PaneFocusReducerTests.swift`

Modify:

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`
- `Ibudo/WorkspaceTabActionContextProjection.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`
- `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
- `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

## Task 1: Runtime Focus And Lifecycle Model

**Owner:** GPT-5.5 Medium implementation subagent.

**Files:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
- Create: `IbudoPaneRuntime/WorkspaceTabs/PaneContentLifecycleModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`
- Test: `IbudoTests/PaneRuntime/PaneFocusReducerTests.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`

- [ ] **Step 1: Write failing focus reducer tests**

Create `IbudoTests/PaneRuntime/PaneFocusReducerTests.swift`:

```swift
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class PaneFocusReducerTests: XCTestCase {
  func testFocusingTerminalUpdatesFocusedAndLastTerminalLikePane() {
    var focus = WorkspaceTabFocusState()
    let panes = [
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1")
    ]

    let result = PaneFocusReducer.focus("pane-1", in: panes, state: &focus)

    XCTAssertEqual(result, .focused("pane-1"))
    XCTAssertEqual(focus.focusedPaneContentID, "pane-1")
    XCTAssertEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-1")
    XCTAssertEqual(focus.focusHistory, ["pane-1"])
  }

  func testFocusingNonTerminalKeepsLastTerminalLikePane() {
    var focus = WorkspaceTabFocusState(
      focusedPaneContentID: "pane-1",
      lastFocusedTerminalLikePaneContentID: "pane-1",
      focusHistory: ["pane-1"]
    )
    let panes = [
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1"),
      PaneContentRecord(id: "pane-2", displayIndex: 2, kind: .browser, fallbackTitle: "Browser 2"),
    ]

    let result = PaneFocusReducer.focus("pane-2", in: panes, state: &focus)

    XCTAssertEqual(result, .focused("pane-2"))
    XCTAssertEqual(focus.focusedPaneContentID, "pane-2")
    XCTAssertEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-1")
    XCTAssertEqual(focus.focusHistory, ["pane-2", "pane-1"])
  }

  func testFocusHistoryIsDeduplicatedAndBounded() {
    var focus = WorkspaceTabFocusState()
    let panes = (1 ... 25).map {
      PaneContentRecord(
        id: PaneContentID("pane-\($0)"),
        displayIndex: $0,
        kind: .terminal,
        fallbackTitle: "Terminal \($0)"
      )
    }

    panes.forEach { pane in
      _ = PaneFocusReducer.focus(pane.id, in: panes, state: &focus)
    }
    _ = PaneFocusReducer.focus("pane-10", in: panes, state: &focus)

    XCTAssertEqual(focus.focusHistory.first, "pane-10")
    XCTAssertEqual(focus.focusHistory.count, 20)
    XCTAssertEqual(Set(focus.focusHistory).count, focus.focusHistory.count)
  }

  func testPruneRestoresValidFocusedPaneAndTerminalLikePane() {
    var focus = WorkspaceTabFocusState(
      focusedPaneContentID: "pane-3",
      lastFocusedTerminalLikePaneContentID: "pane-2",
      focusHistory: ["pane-3", "pane-2", "pane-1"]
    )
    let panes = [
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1"),
      PaneContentRecord(id: "pane-4", displayIndex: 4, kind: .browser, fallbackTitle: "Browser 4"),
    ]

    let result = PaneFocusReducer.prune(in: panes, state: &focus)

    XCTAssertEqual(result, .restored("pane-1"))
    XCTAssertEqual(focus.focusedPaneContentID, "pane-1")
    XCTAssertEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-1")
    XCTAssertEqual(focus.focusHistory, ["pane-1"])
  }
}
```

- [ ] **Step 2: Run focus reducer tests and verify red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-focus-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneFocusReducerTests
```

Expected: fail because `PaneFocusReducer` and focus result types do not exist.

- [ ] **Step 3: Add focus and lifecycle model code**

Create `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`:

```swift
import IbudoCore

public enum PaneFocusResult: Equatable, Sendable {
  case focused(PaneContentID)
  case restored(PaneContentID)
  case unchanged(PaneContentID?)
  case notFound(PaneContentID)
  case cleared
}

public enum PaneFocusReducer {
  private static let historyLimit = 20

  public static func focus(
    _ paneID: PaneContentID,
    in panes: [PaneContentRecord],
    state: inout WorkspaceTabFocusState
  ) -> PaneFocusResult {
    guard let pane = panes.first(where: { $0.id == paneID }) else {
      return .notFound(paneID)
    }

    state.focusedPaneContentID = pane.id
    if pane.kind.isTerminalLike {
      state.lastFocusedTerminalLikePaneContentID = pane.id
    }
    remember(pane.id, state: &state)
    return .focused(pane.id)
  }

  public static func prune(
    in panes: [PaneContentRecord],
    state: inout WorkspaceTabFocusState
  ) -> PaneFocusResult {
    let validIDs = Set(panes.map(\.id))
    state.focusHistory = state.focusHistory.filter { validIDs.contains($0) }
    state.focusHistory = deduplicated(state.focusHistory)
    if state.focusHistory.count > historyLimit {
      state.focusHistory = Array(state.focusHistory.prefix(historyLimit))
    }

    if let terminalLike = state.lastFocusedTerminalLikePaneContentID,
      !panes.contains(where: { $0.id == terminalLike && $0.kind.isTerminalLike })
    {
      state.lastFocusedTerminalLikePaneContentID = panes
        .first { pane in
          pane.kind.isTerminalLike && state.focusHistory.contains(pane.id)
        }?
        .id
        ?? panes.first(where: { $0.kind.isTerminalLike })?.id
    }

    if let focused = state.focusedPaneContentID, validIDs.contains(focused) {
      return .unchanged(focused)
    }

    if let restored = state.focusHistory.first {
      state.focusedPaneContentID = restored
      return .restored(restored)
    }

    if let fallback = panes.first?.id {
      state.focusedPaneContentID = fallback
      remember(fallback, state: &state)
      if state.lastFocusedTerminalLikePaneContentID == nil,
        panes.first(where: { $0.id == fallback })?.kind.isTerminalLike == true
      {
        state.lastFocusedTerminalLikePaneContentID = fallback
      }
      return .restored(fallback)
    }

    state.focusedPaneContentID = nil
    state.lastFocusedTerminalLikePaneContentID = nil
    return .cleared
  }

  private static func remember(_ paneID: PaneContentID, state: inout WorkspaceTabFocusState) {
    state.focusHistory = deduplicated([paneID] + state.focusHistory)
    if state.focusHistory.count > historyLimit {
      state.focusHistory = Array(state.focusHistory.prefix(historyLimit))
    }
  }

  private static func deduplicated(_ ids: [PaneContentID]) -> [PaneContentID] {
    var seen: Set<PaneContentID> = []
    return ids.filter { seen.insert($0).inserted }
  }
}
```

Create `IbudoPaneRuntime/WorkspaceTabs/PaneContentLifecycleModels.swift`:

```swift
import IbudoCore

public enum PaneContentLifecycleState: String, Equatable, Sendable {
  case recorded
  case mounted
  case focused
  case closing
  case closed
  case destroyed
  case failed
}

public enum PaneContentCloseResult: Equatable, Sendable {
  case closed(PaneContentID, focusedPaneContentID: PaneContentID?)
  case lastPaneRejected(PaneContentID)
  case notFound(PaneContentID)
}

public enum PaneContentReplaceResult: Equatable, Sendable {
  case replaced(old: PaneContentID, new: PaneContentID)
  case duplicatePaneContentID(PaneContentID)
  case notFound(PaneContentID)
}

public enum PaneContentMoveResult: Equatable, Sendable {
  case moved(PaneContentID, targetSlotID: PaneSlotID)
  case paneNotFound(PaneContentID)
  case slotNotFound(PaneSlotID)
}

public protocol PaneContentLifecycleRecording: AnyObject {
  func recordPaneFocus(tabID: WorkspaceTabID, paneID: PaneContentID, paneKind: PaneKind)
  func recordPaneClose(tabID: WorkspaceTabID, paneID: PaneContentID, paneKind: PaneKind)
  func recordPaneMount(tabID: WorkspaceTabID, paneID: PaneContentID, paneKind: PaneKind)
  func recordPaneLifecycleFailure(
    tabID: WorkspaceTabID,
    paneID: PaneContentID?,
    diagnosticCode: String
  )
}
```

Modify `WorkspaceTabTracing.swift` to include `PaneContentLifecycleRecording` only if the new protocol is not kept in `PaneContentLifecycleModels.swift`.

Modify `WorkspaceTabStore`:

- add `private weak var paneLifecycleRecorder: PaneContentLifecycleRecording?`
- add an init parameter `paneLifecycleRecorder: PaneContentLifecycleRecording? = nil`
- initialize the default tab with `focusedPaneContentID`, `lastFocusedTerminalLikePaneContentID`, and `focusHistory` set to the initial terminal pane
- initialize created tabs the same way
- add `focusPaneContent(_:in:now:)`
- add `reconcileFocus(in:now:)`
- add `closePaneContent(_:in:now:)`
- add `replacePaneContent(_:with:in:now:)`
- add `movePaneContent(_:to:in:now:)`

- [ ] **Step 4: Run focus/store tests and verify green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-focus-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneFocusReducerTests -only-testing:IbudoTests/WorkspaceTabStoreTests
```

Expected: pass.

## Task 2: Store Operations And Action Context Projection

**Owner:** GPT-5.5 Medium implementation subagent.

**Files:**

- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`

- [ ] **Step 1: Write failing action-context tests**

Modify `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`:

```swift
func testActionContextIncludesFocusedPaneAndLastTerminalLikePane() {
  let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

  let context = store.actionContext(focusedWindowID: "window-1")

  XCTAssertEqual(context.focusedPane?.id, "pane-1")
  XCTAssertEqual(context.focusedPane?.index, 1)
  XCTAssertEqual(context.focusedPane?.kind, .terminal)
  XCTAssertEqual(context.focusedPane?.title, "Terminal 1")
  XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
  XCTAssertNil(context.lastTerminalLikePane?.localCWD)
  XCTAssertNil(context.lastTerminalLikePane?.remoteCWD)
}

func testActionContextUsesSelectedTabFocusState() {
  let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  _ = store.createTab()
  _ = store.selectTab("tab-1")

  let context = store.actionContext(focusedWindowID: "window-1")

  XCTAssertEqual(context.workspaceTab?.id, "tab-1")
  XCTAssertEqual(context.focusedPane?.id, "pane-1")
  XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
}
```

Update the existing `testActionContextIncludesWindowWorkspaceTabAndActivePanelMode` assertions so `focusedPane` and `lastTerminalLikePane` are no longer expected to be nil.

- [ ] **Step 2: Run action-context tests and verify red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-context-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionContextTests
```

Expected: fail because action context does not yet project pane focus.

- [ ] **Step 3: Implement projection helpers**

Modify `Ibudo/WorkspaceTabActionContextProjection.swift`:

```swift
func focusedPaneContext(for tab: WorkspaceTabRecord?) -> PaneActionContext? {
  guard
    let tab,
    let paneID = tab.focusState.focusedPaneContentID,
    let pane = tab.paneContents.first(where: { $0.id == paneID })
  else {
    return nil
  }

  return PaneActionContext(
    id: pane.id,
    index: pane.displayIndex,
    kind: pane.kind,
    title: pane.effectiveTitle
  )
}

func lastTerminalLikePaneContext(for tab: WorkspaceTabRecord?) -> TerminalLikeActionContext? {
  guard
    let tab,
    let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
    tab.paneContents.contains(where: { $0.id == paneID && $0.kind.isTerminalLike })
  else {
    return nil
  }

  return TerminalLikeActionContext(id: paneID)
}
```

Use those helpers in both `actionContext(focusedWindowID:)` and `actionContext(tabID:focusedWindowID:)`.

- [ ] **Step 4: Run projection tests and verify green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-context-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionContextTests -only-testing:IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Expected: pass.

## Task 3: Bonsplit Focus Reconciliation

**Owner:** GPT-5.5 Medium implementation subagent.

**Files:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

- [ ] **Step 1: Write failing Bonsplit focus tests**

Modify `BonsplitSurfaceHarness` in `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`:

```swift
private(set) var focusedPaneContentIDs: [PaneContentID] = []
```

Pass a new closure to `BonsplitWorkspaceTabSurface`:

```swift
focusPaneContent: { [weak self] paneID in
  self?.focusedPaneContentIDs.append(paneID)
  return .focused(paneID)
},
```

Add tests:

```swift
func testSplitRightFocusesCreatedPaneContent() {
  let harness = BonsplitSurfaceHarness()
  let surface = harness.makeSurface()

  surface.splitRight(from: surface.controller.focusedPaneId!)

  XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
}

func testBonsplitFocusCallbackFocusesSelectedPaneContent() {
  let harness = BonsplitSurfaceHarness()
  let surface = harness.makeSurface()

  let firstPane = surface.controller.focusedPaneId!
  surface.splitRight(from: firstPane)
  surface.controller.focusPane(firstPane)
  surface.splitTabBar(surface.controller, didFocusPane: firstPane)

  XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-1")
}
```

Modify `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`:

```swift
func testSplitFocusUpdatesStoreFocusStateAndActionContext() {
  let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

  guard let surface = projection.selectedBonsplitSurface(),
    let paneID = surface.controller.focusedPaneId
  else {
    return XCTFail("Expected selected workspace tab Bonsplit surface")
  }

  surface.splitRight(from: paneID)
  projection.refresh()

  XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-2")
  XCTAssertEqual(projection.actionContext().focusedPane?.id, "pane-2")
  XCTAssertEqual(projection.actionContext().lastTerminalLikePane?.id, "pane-2")
}
```

- [ ] **Step 2: Run app-shell tests and verify red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-bonsplit-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: fail because `BonsplitWorkspaceTabSurface` has no focus callback and projection does not focus new panes.

- [ ] **Step 3: Implement Bonsplit focus bridge**

Modify `BonsplitWorkspaceTabSurface` initializer to accept:

```swift
private let focusPaneContent: (PaneContentID) -> PaneFocusResult
```

Add an initializer parameter:

```swift
focusPaneContent: @escaping (PaneContentID) -> PaneFocusResult = { .notFound($0) },
```

Add a helper:

```swift
private func focusPaneContent(for bonsplitPaneID: PaneID) {
  guard
    let slotID = paneIDMap[bonsplitPaneID],
    let slotRecord = knownSlotRecordsByID[slotID],
    let paneContentID = slotRecord.selectedContentID ?? slotRecord.contentIDs.first
  else {
    return
  }

  _ = focusPaneContent(paneContentID)
}
```

Call the helper:

- after `controller.focusPane(newPaneID)` in `split(from:edge:)`
- inside `splitTabBar(_:didFocusPane:)` before or after `reconcile()`
- after restore when selected slot focus is applied and the selected slot resolves to a selected pane content ID

Modify `WorkspaceTabActionContextProjection.bonsplitSurface(for:)` to pass:

```swift
focusPaneContent: { [workspaceTabStore] paneID in
  workspaceTabStore.focusPaneContent(paneID, in: tab.id)
},
```

- [ ] **Step 4: Run app-shell tests and verify green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-bonsplit-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: pass.

## Task 4: Lifecycle Trace Wiring And Regression Sweep

**Owner:** GPT-5.5 Medium implementation subagent.

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift` to pass the existing runtime trace-backed lifecycle recorder into `WorkspaceTabStore` when runtime assembly owns one.
- Modify: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift` or `IbudoTests/RuntimeLaunchBootstrapTests.swift`.
- Modify: `IbudoTests/Diagnostics/PaneLifecycleTraceRecorderTests.swift` only if existing recorder coverage needs attributes aligned.

- [ ] **Step 1: Write failing lifecycle wiring test**

Add a focused store-level recorder test using a `RecordingPaneContentLifecycleRecorder`. Runtime trace bridging can remain covered by the existing `PaneLifecycleTraceRecorderTests`; this task only needs to prove `WorkspaceTabStore` calls the lifecycle recorder seam.

Expected pure recorder test shape:

```swift
func testFocusPaneContentRecordsLifecycleFocusEvent() {
  let recorder = RecordingPaneContentLifecycleRecorder()
  let store = WorkspaceTabStore(
    idGenerator: .deterministic(prefix: "tab"),
    paneLifecycleRecorder: recorder
  )

  _ = store.focusPaneContent("pane-1", in: "tab-1")

  XCTAssertEqual(recorder.events, ["focus:tab-1:pane-1:terminal"])
}
```

- [ ] **Step 2: Run lifecycle tests and verify red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-lifecycle-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests
```

Expected: fail if recorder wiring is missing.

- [ ] **Step 3: Implement minimal lifecycle recording**

Implementation rules:

- `focusPaneContent` records focus only when the focused pane changes, or when initializing/focusing through an explicit user/runtime action that currently has no recorded focus.
- `closePaneContent` records close after structural close is accepted.
- Missing/stale focus requests call `recordPaneLifecycleFailure` with `diagnosticCode: "pane_focus_missing"`.
- Do not record Activity Events for routine focus.

- [ ] **Step 4: Run focused regression suite**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneFocusReducerTests -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/WorkspaceTabActionContextTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests
```

Expected: pass.

## Task 5: Review And Final Verification

**Owner:** orchestrator plus GPT-5.5 High review subagent.

- [ ] **Step 1: Self-review plan/spec coverage**

Check every exit criterion in `docs/specs/2026-06-11-ibudo-panes-layout-03-design.md`:

- focused pane drives action context
- last focused terminal-like pane is separate
- closing/replacing/moving panes update focus deterministically
- focus changes emit trace evidence when useful

- [ ] **Step 2: Dispatch spec adherence reviewer**

Use GPT-5.5 Medium. Provide:

- spec path
- plan path
- changed files
- focused test commands and results
- instruction to check only spec adherence and scope creep

- [ ] **Step 3: Dispatch code reviewer**

Use GPT-5.5 High. Provide:

- instruction to load `review-code-changes`
- changed files and diff context
- focused test commands and results
- instruction to prioritize correctness, maintainability, hidden regressions, and missing tests

- [ ] **Step 4: Fix accepted review findings**

Apply accepted fixes with tests first when behavior changes. Keep every fix inside `.03` scope.

- [ ] **Step 5: Run final verification**

Run:

```sh
just test
```

Run:

```sh
git diff --check
```

Expected: both pass. If `just test` is too slow or blocked by environment, run the focused xcodebuild suite from Task 4 and report the limitation.
