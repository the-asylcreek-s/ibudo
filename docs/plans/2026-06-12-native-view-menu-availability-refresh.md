# Native View Menu Availability Refresh Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make native View menu enabled states refresh after pane and workspace-tab changes, so the menu matches command-palette availability.

**Architecture:** Keep action availability centralized in the existing dispatcher. Add a small observed revision on `WorkspaceTabActionContextProjection`, bump it after pane/workspace-tab mutations, and make SwiftUI Commands read that revision when building the native View menu. Do not make `WorkspaceTabStore` observable.

**Tech Stack:** Swift, SwiftUI Commands, Observation, XCTest, xcodebuild, macOS Accessibility scripting for final live verification.

---

## File Structure

- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  - Owns the observed `viewMenuAvailabilityRevision`.
  - Refreshes the revision when direct Bonsplit/projection callbacks mutate pane layout, focus, close, or workspace-tab state.

- Modify: `Ibudo/IbudoApp.swift`
  - Bumps the projection revision from post-dispatch observation for `pane.*` and `workspace_tab.*` actions.
  - Makes `viewMenuCommands` depend on the observed revision.
  - Exposes a small tested action-classification helper.

- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
  - Tests projection revision changes for direct pane layout mutation and workspace-tab dispatch.

- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
  - Tests which action families refresh native View menu availability.

## Constraints

- Do not change action availability rules.
- Do not make `WorkspaceTabStore` observable.
- Do not add comments to application code.
- Do not commit unless the user explicitly asks.

---

### Task 1: Add Failing Tests

**Files:**

- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add projection revision tests**

Add these tests inside `AppShellWorkspaceTabIntegrationTests`, after `testWorkspaceTabProjectionRefreshesAfterStoreBackedTabMutations`:

```swift
  func testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterWorkspaceTabDispatch() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )
    let initialRevision = projection.viewMenuAvailabilityRevision

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }

    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterPaneLayoutMutation() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let initialRevision = projection.viewMenuAvailabilityRevision

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }
```

- [ ] **Step 2: Add action-family test**

Add this test inside `CommandRoutingLaunchBootstrapTests`, after `testViewMenuPaneCommandsAreGrouped`:

```swift
  func testViewMenuAvailabilityRefreshIncludesPaneAndWorkspaceTabActions() {
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "pane.split_right"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "pane.focus_left"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace_tab.next"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace_tab.close"))
    XCTAssertFalse(IbudoApp.shouldRefreshViewMenuAvailability(after: "command_palette.open"))
    XCTAssertFalse(IbudoApp.shouldRefreshViewMenuAvailability(after: "diagnostics.copy_action_context"))
  }
```

- [ ] **Step 3: Run the new tests and verify they fail**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-view-menu-refresh-plan CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests/testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterWorkspaceTabDispatch -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests/testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterPaneLayoutMutation -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuAvailabilityRefreshIncludesPaneAndWorkspaceTabActions
```

Expected: FAIL with compiler errors for missing `viewMenuAvailabilityRevision` and missing `shouldRefreshViewMenuAvailability(after:)`.

---

### Task 2: Add Projection Availability Revision

**Files:**

- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

- [ ] **Step 1: Add the observed revision and refresh method**

In `WorkspaceTabActionContextProjection`, replace the property block:

```swift
public final class WorkspaceTabActionContextProjection {
  public private(set) var model: WorkspaceTabStripModel
  private let workspaceTabStore: WorkspaceTabStore
```

with:

```swift
public final class WorkspaceTabActionContextProjection {
  public private(set) var model: WorkspaceTabStripModel
  public private(set) var viewMenuAvailabilityRevision = 0
  private let workspaceTabStore: WorkspaceTabStore
```

Add this method before `refresh()`:

```swift
  public func refreshViewMenuAvailability() {
    viewMenuAvailabilityRevision &+= 1
  }
```

- [ ] **Step 2: Refresh revision after workspace-tab projection dispatch**

Replace this block in `dispatchWorkspaceTabAction`:

```swift
    if request.id.rawValue.hasPrefix("workspace_tab.") {
      refresh()
    }
```

with:

```swift
    if request.id.rawValue.hasPrefix("workspace_tab.") {
      refresh()
      refreshViewMenuAvailability()
    }
```

- [ ] **Step 3: Refresh revision after direct surface snapshot mutation**

In `bonsplitSurface(for:)`, replace:

```swift
      applySnapshot: { [workspaceTabStore] snapshot, paneContent in
        workspaceTabStore.applyBonsplitLayoutSnapshot(
          snapshot,
          to: tab.id,
          appendingPaneContent: paneContent
        )
      },
```

with:

```swift
      applySnapshot: { [workspaceTabStore, weak self] snapshot, paneContent in
        let result = workspaceTabStore.applyBonsplitLayoutSnapshot(
          snapshot,
          to: tab.id,
          appendingPaneContent: paneContent
        )
        if case .applied = result {
          self?.refreshViewMenuAvailability()
        }
        return result
      },
```

- [ ] **Step 4: Refresh revision after direct surface focus mutation**

Replace:

```swift
      focusPaneContent: { [workspaceTabStore] paneID in
        workspaceTabStore.focusPaneContent(paneID, in: tab.id)
      },
```

with:

```swift
      focusPaneContent: { [workspaceTabStore, weak self] paneID in
        let result = workspaceTabStore.focusPaneContent(paneID, in: tab.id)
        if case .focused = result {
          self?.refreshViewMenuAvailability()
        }
        if case .unchanged = result {
          self?.refreshViewMenuAvailability()
        }
        return result
      },
```

- [ ] **Step 5: Refresh revision after direct surface close mutation**

Replace:

```swift
      closePaneContent: { [workspaceTabStore] paneID in
        workspaceTabStore.closePaneContent(paneID, in: tab.id)
      },
```

with:

```swift
      closePaneContent: { [workspaceTabStore, weak self] paneID in
        let result = workspaceTabStore.closePaneContent(paneID, in: tab.id)
        if case .closed = result {
          self?.refreshViewMenuAvailability()
        }
        return result
      },
```

- [ ] **Step 6: Run projection tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-view-menu-refresh-plan CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests/testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterWorkspaceTabDispatch -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests/testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterPaneLayoutMutation
```

Expected: PASS.

---

### Task 3: Wire Native Commands To The Revision

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Refresh projection revision from post-dispatch observation**

In `makeWorkspaceTabDispatchObserver`, replace:

```swift
  { request, result in
    guard request.id.rawValue.hasPrefix("workspace_tab.") else {
      return
    }
    projectionProvider()?.refresh()
```

with:

```swift
  { request, result in
    if IbudoApp.shouldRefreshViewMenuAvailability(after: request.id) {
      projectionProvider()?.refreshViewMenuAvailability()
    }

    guard request.id.rawValue.hasPrefix("workspace_tab.") else {
      return
    }
    projectionProvider()?.refresh()
```

- [ ] **Step 2: Add action-family helper**

Inside `extension IbudoApp`, before `viewMenuCommands`, add:

```swift
  static func shouldRefreshViewMenuAvailability(after actionID: ActionID) -> Bool {
    actionID.rawValue.hasPrefix("pane.") || actionID.rawValue.hasPrefix("workspace_tab.")
  }
```

- [ ] **Step 3: Make native View menu depend on the observed revision**

Replace:

```swift
  fileprivate var viewMenuCommands: some View {
    ForEach(Array(AppShellViewMenuDescriptor.sections.enumerated()), id: \.element.title) {
      index, section in
      if index > 0 {
        Divider()
      }
      ForEach(section.items, id: \.actionID) { item in
        viewMenuCommandButton(item)
      }
    }
  }
```

with:

```swift
  fileprivate var viewMenuCommands: some View {
    viewMenuCommands(
      availabilityRevision: workspaceTabActionContextProjection?.viewMenuAvailabilityRevision ?? 0
    )
  }

  @ViewBuilder
  fileprivate func viewMenuCommands(availabilityRevision: Int) -> some View {
    ForEach(Array(AppShellViewMenuDescriptor.sections.enumerated()), id: \.element.title) {
      index, section in
      if index > 0 {
        Divider()
      }
      ForEach(section.items, id: \.actionID) { item in
        viewMenuCommandButton(item, availabilityRevision: availabilityRevision)
      }
    }
  }
```

- [ ] **Step 4: Pass the revision through command button availability**

Replace:

```swift
  fileprivate func viewMenuCommandButton(_ item: AppShellViewMenuDescriptor.Item) -> some View {
```

with:

```swift
  fileprivate func viewMenuCommandButton(
    _ item: AppShellViewMenuDescriptor.Item,
    availabilityRevision: Int
  ) -> some View {
```

Replace:

```swift
    buttonWithShortcut.disabled(!isViewMenuActionAvailable(item.actionID))
```

with:

```swift
    buttonWithShortcut.disabled(
      !isViewMenuActionAvailable(item.actionID, availabilityRevision: availabilityRevision)
    )
```

Replace:

```swift
  fileprivate func isViewMenuActionAvailable(_ actionID: ActionID) -> Bool {
```

with:

```swift
  fileprivate func isViewMenuActionAvailable(
    _ actionID: ActionID,
    availabilityRevision: Int
  ) -> Bool {
    _ = availabilityRevision
```

Keep the existing body after `guard let runtime else { ... }`.

- [ ] **Step 5: Run helper test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-view-menu-refresh-plan CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuAvailabilityRefreshIncludesPaneAndWorkspaceTabActions
```

Expected: PASS.

---

### Task 4: Verify Focused Runtime Behavior

**Files:**

- Verify: `Ibudo/IbudoApp.swift`
- Verify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Verify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- Verify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Run the focused regression set**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-view-menu-refresh-plan CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests/testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterWorkspaceTabDispatch -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests/testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterPaneLayoutMutation -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuAvailabilityRefreshIncludesPaneAndWorkspaceTabActions -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneSplitRightActionDispatchesThroughRuntimeHandler -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneFocusLeftReturnsUnavailableAtBoundaryAndKeepsFocus -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testWorkspaceTabNextAndPreviousWrapAtBoundaries -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneCloseAvailabilityUsesRequestTargetWhenStoreSelectionDiffers
```

Expected: PASS.

- [ ] **Step 2: Run command palette shared-availability tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-view-menu-refresh-plan CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRootSearchSourceTests/testActionRowsUseSharedAvailability -only-testing:IbudoTests/RootSearchEngineTests/testPaneRowsUseSharedAvailabilityForSecondaryActions
```

Expected: PASS.

---

### Task 5: Verify Native Menu In The Live App

**Files:**

- Verify built app from `xcodebuild` output.
- Inspect: `$HOME/Library/Logs/Ibudo/runtime.trace.ndjson`

- [ ] **Step 1: Build the app**

Run:

```bash
xcodebuild -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-view-menu-refresh-plan CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES build
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 2: Launch the built app**

Run:

```bash
/tmp/ibudo-view-menu-refresh-plan/Build/Products/Debug/Ibudo.app/Contents/MacOS/Ibudo
```

Expected: Ibudo opens.

- [ ] **Step 3: Record native menu baseline**

Run:

```bash
osascript -e 'tell application "System Events"' -e 'tell process "Ibudo"' -e 'set frontmost to true' -e 'click menu bar item "View" of menu bar 1' -e 'delay 0.2' -e 'tell menu 1 of menu bar item "View" of menu bar 1' -e 'set focusRightEnabled to enabled of menu item "Focus Right"' -e 'set splitRightEnabled to enabled of menu item "Split Right"' -e 'set toggleEnabled to enabled of menu item "Toggle Maximize"' -e 'set closeEnabled to enabled of menu item "Close Pane"' -e 'end tell' -e 'key code 53' -e 'return "Focus Right|" & focusRightEnabled & ", Split Right|" & splitRightEnabled & ", Toggle Maximize|" & toggleEnabled & ", Close Pane|" & closeEnabled' -e 'end tell' -e 'end tell'
```

Expected in one-pane state:

```text
Focus Right|false, Split Right|true, Toggle Maximize|false, Close Pane|false
```

- [ ] **Step 4: Split right through the native menu and re-read availability**

Run:

```bash
osascript -e 'tell application "System Events"' -e 'tell process "Ibudo"' -e 'set frontmost to true' -e 'click menu bar item "View" of menu bar 1' -e 'delay 0.2' -e 'click menu item "Split Right" of menu 1 of menu bar item "View" of menu bar 1' -e 'delay 1.0' -e 'click menu bar item "View" of menu bar 1' -e 'delay 0.2' -e 'tell menu 1 of menu bar item "View" of menu bar 1' -e 'set focusLeftEnabled to enabled of menu item "Focus Left"' -e 'set focusRightEnabled to enabled of menu item "Focus Right"' -e 'set moveLeftEnabled to enabled of menu item "Move Left"' -e 'set moveRightEnabled to enabled of menu item "Move Right"' -e 'set toggleEnabled to enabled of menu item "Toggle Maximize"' -e 'set closeEnabled to enabled of menu item "Close Pane"' -e 'set splitRightEnabled to enabled of menu item "Split Right"' -e 'end tell' -e 'key code 53' -e 'return "Focus Left|" & focusLeftEnabled & ", Focus Right|" & focusRightEnabled & ", Move Left|" & moveLeftEnabled & ", Move Right|" & moveRightEnabled & ", Toggle Maximize|" & toggleEnabled & ", Close Pane|" & closeEnabled & ", Split Right|" & splitRightEnabled' -e 'end tell' -e 'end tell'
```

Expected after the split, with focus on the right pane:

```text
Focus Left|true, Focus Right|false, Move Left|true, Move Right|false, Toggle Maximize|true, Close Pane|true, Split Right|true
```

- [ ] **Step 5: Confirm runtime state**

Run:

```bash
tail -n 80 "$HOME/Library/Logs/Ibudo/runtime.trace.ndjson"
```

Expected newest relevant entries include:

```text
"name":"pane_layout.split_right"
"name":"pane_layout.reconcile"
"pane_layout.slot_count":2
"action.id":"pane.split_right"
"action.result":"succeeded"
"action.source":"menu"
```

- [ ] **Step 6: Stop the launched app**

Close the Ibudo window or stop the foreground executable with `Ctrl-C`.

Expected: no running test-launched Ibudo process remains.

---

## Self-Review

- Spec coverage: This plan covers the confirmed stale native menu behavior after pane mutation, while keeping dispatcher availability unchanged and retaining command-palette behavior.
- Placeholder scan: No task uses placeholder instructions; each code step includes concrete snippets or exact commands.
- Type consistency: The plan defines `viewMenuAvailabilityRevision`, `refreshViewMenuAvailability()`, and `shouldRefreshViewMenuAvailability(after:)` before later tasks use them.
- Commit policy: The plan intentionally omits commit steps because repository instructions say never commit unless explicitly requested.
