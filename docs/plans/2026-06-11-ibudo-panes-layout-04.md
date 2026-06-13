# Ibudo Panes Layout 04 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add user-facing pane operations for `panes-layout.04` through the action registry, including Bonsplit-visible split, focus, close, zoom, reorder, move, and edge-drop affordances.

**Architecture:** Keep `WorkspaceTabStore` as the product-state owner and Bonsplit as the layout engine. Add action descriptors and runtime handlers that call narrow `BonsplitWorkspaceTabSurface` operation methods, then make Bonsplit UI hooks dispatch `ActionRequest` before any layout mutation.

**Tech Stack:** Swift, XCTest, SwiftUI/AppKit, Bonsplit 1.1.1, `IbudoCommands`, `IbudoPaneRuntime`, `IbudoAppShell`, runtime trace infrastructure.

---

## Constraints

- Do not commit. Project instructions say commits require explicit user request.
- Use TDD for each task: write focused failing tests, run them red, implement, rerun green.
- Keep `.04` scoped to placeholder pane contents and Bonsplit-backed operation routing.
- Do not add real terminal, SSH, browser, file preview, Changes, storage restore, file drops, or new terminal/browser pane creation.
- Do not add a new top-level `Pane` menu. Put pane operation commands under the native `View` menu.
- Unsupported Bonsplit affordances stay out of `.04`; do not add throwaway tests for future New Terminal/New Browser, file drops, close-others, pin, unread, reload, duplicate, or generic move picker behavior.

## Files

Create:

- `IbudoPaneRuntime/WorkspaceTabs/PaneOperationModels.swift`
- `IbudoCommands/PaneActionHandlers.swift`
- `IbudoCommands/RootSearch/PaneRootSearchSource.swift`
- `IbudoTests/PaneRuntime/PaneOperationTests.swift`
- `IbudoTests/Commands/PaneActionTests.swift`

Modify:

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`
- `IbudoCommands/BuiltInActions.swift`
- `IbudoCommands/RootSearch/RootSearchModels.swift`
- `IbudoCommands/RootSearch/RootSearchEngine.swift`
- `IbudoStorage/Configuration/IbudoKeymap.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- `IbudoAppShell/AppChrome/BonsplitPaneLayoutView.swift`
- `IbudoAppShell/AppChrome/AppShellView.swift`
- `IbudoAppShell/Commands/AppShortcutMonitor.swift` only if Tab-key normalization needs shell evidence
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`
- `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- `IbudoTests/Commands/RootSearchEngineTests.swift`
- `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
- `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapTests.swift`

## Task 1: Runtime Pane Operation Model

**Files:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/PaneOperationModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`
- Test: `IbudoTests/PaneRuntime/PaneOperationTests.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`

- [ ] **Step 1: Write failing pane operation model tests**

Create `IbudoTests/PaneRuntime/PaneOperationTests.swift`:

```swift
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class PaneOperationTests: XCTestCase {
  func testRenamePaneStoresTrimmedTitleOverride() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.focusedPaneContentID!

    let result = store.renamePaneContent(paneID, in: tabID, title: "  server  ")

    XCTAssertEqual(result, .renamed(paneID))
    XCTAssertEqual(store.selectedTab!.paneContents.first?.titleOverride, "server")
    XCTAssertEqual(store.selectedTab!.paneContents.first?.effectiveTitle, "server")
  }

  func testRenamePaneRejectsEmptyTitle() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.focusedPaneContentID!

    let result = store.renamePaneContent(paneID, in: tabID, title: "   ")

    XCTAssertEqual(result, .invalidTitle)
    XCTAssertNil(store.selectedTab!.paneContents.first?.titleOverride)
  }

  func testClearPaneTitleRemovesOnlyOverride() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.focusedPaneContentID!
    _ = store.renamePaneContent(paneID, in: tabID, title: "server")

    let result = store.clearPaneContentTitle(paneID, in: tabID)

    XCTAssertEqual(result, .cleared(paneID))
    XCTAssertNil(store.selectedTab!.paneContents.first?.titleOverride)
    XCTAssertEqual(store.selectedTab!.paneContents.first?.effectiveTitle, "Terminal 1")
  }

  func testMaximizePaneIsSessionOnlyTabState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let sourcePaneID = store.selectedTab!.focusState.focusedPaneContentID!
    let reservation = store.reservePlaceholderPaneIdentity(for: tabID)
    let snapshot = WorkspaceTabLayoutState.initial(
      slotID: PaneSlotID("slot-1"),
      paneContentID: sourcePaneID,
      now: Date(timeIntervalSince1970: 1)
    )
    _ = store.applyBonsplitLayoutSnapshot(
      WorkspaceTabLayoutState(
        root: .split(SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: reservation.slotID)
        )),
        selectedSlotID: "slot-1",
        slotRecords: [
          PaneSlotRecord(id: "slot-1", contentIDs: [sourcePaneID], selectedContentID: sourcePaneID, createdAt: Date(), updatedAt: Date()),
          PaneSlotRecord(id: reservation.slotID, contentIDs: [reservation.paneContent.id], selectedContentID: reservation.paneContent.id, createdAt: Date(), updatedAt: Date()),
        ]
      ),
      to: tabID,
      appendingPaneContent: reservation.paneContent
    )

    XCTAssertEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .maximized(sourcePaneID))
    XCTAssertEqual(store.selectedTab!.maximizedPaneContentID, sourcePaneID)
    XCTAssertEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .restored)
    XCTAssertNil(store.selectedTab!.maximizedPaneContentID)
    XCTAssertEqual(store.selectedTab!.layoutState.root.leafSlotIDs.count, 2)
    _ = snapshot
  }

  func testReorderInSlotPreservesPaneIdentityAndSelection() {
    var slot = PaneSlotRecord(
      id: "slot-1",
      contentIDs: ["pane-1", "pane-2", "pane-3"],
      selectedContentID: "pane-2",
      createdAt: Date(),
      updatedAt: Date()
    )

    let result = slot.reorderContent("pane-2", toIndex: 0, now: Date(timeIntervalSince1970: 2))

    XCTAssertEqual(result, .reordered(paneContentID: "pane-2", targetIndex: 0))
    XCTAssertEqual(slot.contentIDs, ["pane-2", "pane-1", "pane-3"])
    XCTAssertEqual(slot.selectedContentID, "pane-2")
  }
}
```

- [ ] **Step 2: Run tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-runtime-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneOperationTests
```

Expected: fail because `PaneOperationModels`, title mutation methods, maximize state, and `PaneSlotRecord.reorderContent` do not exist.

- [ ] **Step 3: Add operation result models**

Create `IbudoPaneRuntime/WorkspaceTabs/PaneOperationModels.swift`:

```swift
import IbudoCore

public enum PaneTitleMutationResult: Equatable, Sendable {
  case renamed(PaneContentID)
  case cleared(PaneContentID)
  case invalidTitle
  case tabNotFound(WorkspaceTabID)
  case paneNotFound(PaneContentID)
}

public enum PaneMaximizeResult: Equatable, Sendable {
  case maximized(PaneContentID)
  case restored
  case unavailableSinglePane
  case tabNotFound(WorkspaceTabID)
  case paneNotFound(PaneContentID)
}

public enum PaneSlotReorderResult: Equatable, Sendable {
  case reordered(paneContentID: PaneContentID, targetIndex: Int)
  case noOp(paneContentID: PaneContentID)
  case paneNotFound(PaneContentID)
}
```

- [ ] **Step 4: Add session-only maximize state**

Modify `WorkspaceTabRecord` in `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`:

```swift
public struct WorkspaceTabRecord: Equatable, Sendable, Identifiable {
  public var id: WorkspaceTabID
  public var displayIndex: Int
  public var userTitleOverride: String?
  public var fallbackTitle: String
  public var layoutState: WorkspaceTabLayoutState
  public var paneContents: [PaneContentRecord]
  public var composerState: ComposerTabState
  public var sidebarState: RightSidebarTabState
  public var focusState: WorkspaceTabFocusState
  public var maximizedPaneContentID: PaneContentID?
  public var createdAt: Date
  public var updatedAt: Date
}
```

Update the initializer to accept `maximizedPaneContentID: PaneContentID? = nil` and assign it.

- [ ] **Step 5: Add title and maximize mutations**

Add to `WorkspaceTabStore`:

```swift
@discardableResult
public func renamePaneContent(
  _ paneID: PaneContentID,
  in tabID: WorkspaceTabID,
  title: String,
  now: Date = Date()
) -> PaneTitleMutationResult {
  guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
    return .tabNotFound(tabID)
  }
  guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneID }) else {
    return .paneNotFound(paneID)
  }

  let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmedTitle.isEmpty else {
    return .invalidTitle
  }

  tabs[tabIndex].paneContents[paneIndex].titleOverride = trimmedTitle
  tabs[tabIndex].updatedAt = now
  return .renamed(paneID)
}

@discardableResult
public func clearPaneContentTitle(
  _ paneID: PaneContentID,
  in tabID: WorkspaceTabID,
  now: Date = Date()
) -> PaneTitleMutationResult {
  guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
    return .tabNotFound(tabID)
  }
  guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneID }) else {
    return .paneNotFound(paneID)
  }

  tabs[tabIndex].paneContents[paneIndex].titleOverride = nil
  tabs[tabIndex].updatedAt = now
  return .cleared(paneID)
}

@discardableResult
public func toggleMaximizedPane(
  _ paneID: PaneContentID,
  in tabID: WorkspaceTabID,
  now: Date = Date()
) -> PaneMaximizeResult {
  guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
    return .tabNotFound(tabID)
  }
  guard tabs[tabIndex].paneContents.contains(where: { $0.id == paneID }) else {
    return .paneNotFound(paneID)
  }
  guard tabs[tabIndex].layoutState.slotRecords.count > 1 else {
    return .unavailableSinglePane
  }

  if tabs[tabIndex].maximizedPaneContentID == paneID {
    tabs[tabIndex].maximizedPaneContentID = nil
    tabs[tabIndex].updatedAt = now
    return .restored
  }

  tabs[tabIndex].maximizedPaneContentID = paneID
  tabs[tabIndex].updatedAt = now
  return .maximized(paneID)
}
```

- [ ] **Step 6: Add slot reorder helper**

Add to `PaneSlotRecord` in `WorkspaceTabLayoutModels.swift`:

```swift
@discardableResult
public mutating func reorderContent(
  _ paneID: PaneContentID,
  toIndex targetIndex: Int,
  now: Date = Date()
) -> PaneSlotReorderResult {
  guard let sourceIndex = contentIDs.firstIndex(of: paneID) else {
    return .paneNotFound(paneID)
  }
  let clampedIndex = max(0, min(targetIndex, contentIDs.count))
  if clampedIndex == sourceIndex || clampedIndex == sourceIndex + 1 {
    return .noOp(paneContentID: paneID)
  }

  let removed = contentIDs.remove(at: sourceIndex)
  let adjustedIndex = clampedIndex > sourceIndex ? clampedIndex - 1 : clampedIndex
  contentIDs.insert(removed, at: adjustedIndex)
  selectedContentID = paneID
  updatedAt = now
  return .reordered(paneContentID: paneID, targetIndex: adjustedIndex)
}
```

- [ ] **Step 7: Run runtime tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-runtime-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneOperationTests -only-testing:IbudoTests/WorkspaceTabStoreTests
```

Expected: pass.

## Task 2: Pane Action Catalog And Handlers

**Files:**

- Create: `IbudoCommands/PaneActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/Commands/PaneActionTests.swift`
- Test: `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- Test: `IbudoTests/Configuration/IbudoKeymapLoaderTests.swift`

- [ ] **Step 1: Write failing action catalog tests**

Create `IbudoTests/Commands/PaneActionTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import XCTest

final class PaneActionTests: XCTestCase {
  func testPaneOperationActionsAreRegistered() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let expected: [ActionID] = [
      "pane.split_right",
      "pane.split_down",
      "pane.close",
      "pane.focus",
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
      "pane.move_left",
      "pane.move_right",
      "pane.move_up",
      "pane.move_down",
      "pane.reorder_in_slot",
      "pane.move_to_slot",
      "pane.split_with_pane",
      "pane.rename",
      "pane.clear_title",
      "pane.toggle_maximize",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.first",
      "workspace_tab.last",
    ]

    expected.forEach { actionID in
      XCTAssertNotNil(registry.descriptor(for: actionID), actionID.rawValue)
    }
  }

  func testDragDropOnlyActionsRequirePayloadSoTheyDoNotAppearAsPlainActionRows() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    XCTAssertTrue(registry.descriptor(for: "pane.reorder_in_slot")!.payloadSchema.fields.values.contains { $0.isRequired })
    XCTAssertTrue(registry.descriptor(for: "pane.move_to_slot")!.payloadSchema.fields.values.contains { $0.isRequired })
    XCTAssertTrue(registry.descriptor(for: "pane.split_with_pane")!.payloadSchema.fields.values.contains { $0.isRequired })
  }
}
```

- [ ] **Step 2: Run action tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-actions-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneActionTests
```

Expected: fail because `PaneActionHandlers` and most descriptors do not exist.

- [ ] **Step 3: Add pane action handler struct**

Create `IbudoCommands/PaneActionHandlers.swift`:

```swift
import IbudoCore

public struct PaneActionHandlers: Sendable {
  public let splitRight: ActionHandler
  public let splitDown: ActionHandler
  public let close: ActionHandler
  public let focus: ActionHandler
  public let focusLeft: ActionHandler
  public let focusRight: ActionHandler
  public let focusUp: ActionHandler
  public let focusDown: ActionHandler
  public let moveLeft: ActionHandler
  public let moveRight: ActionHandler
  public let moveUp: ActionHandler
  public let moveDown: ActionHandler
  public let reorderInSlot: ActionHandler
  public let moveToSlot: ActionHandler
  public let splitWithPane: ActionHandler
  public let rename: ActionHandler
  public let clearTitle: ActionHandler
  public let toggleMaximize: ActionHandler
  public let tabNext: ActionHandler
  public let tabPrevious: ActionHandler
  public let tabFirst: ActionHandler
  public let tabLast: ActionHandler

  public static let unavailable = PaneActionHandlers(handler: unavailableHandler)

  public init(handler: @escaping ActionHandler) {
    self.splitRight = handler
    self.splitDown = handler
    self.close = handler
    self.focus = handler
    self.focusLeft = handler
    self.focusRight = handler
    self.focusUp = handler
    self.focusDown = handler
    self.moveLeft = handler
    self.moveRight = handler
    self.moveUp = handler
    self.moveDown = handler
    self.reorderInSlot = handler
    self.moveToSlot = handler
    self.splitWithPane = handler
    self.rename = handler
    self.clearTitle = handler
    self.toggleMaximize = handler
    self.tabNext = handler
    self.tabPrevious = handler
    self.tabFirst = handler
    self.tabLast = handler
  }

  private static let unavailableHandler: ActionHandler = { _, _ in
    .unavailable(ActionUnavailable(
      reason: "Pane operation runtime is not available yet.",
      diagnosticCode: "missing_pane_operation_runtime"
    ))
  }
}
```

- [ ] **Step 4: Add descriptors in `BuiltInActions`**

Modify built-in registry construction to accept `paneActions: PaneActionHandlers = .unavailable`, pass it through `descriptors(...)`, and replace `paneAndTerminalDescriptors()` with `paneAndTerminalDescriptors(actions: paneActions)`.

Add descriptors with payload schemas:

```swift
private static let optionalPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
  "workspace_tab_id": ActionPayloadField(.string, required: false),
  "pane_id": ActionPayloadField(.string, required: false),
])

private static let requiredPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
  "workspace_tab_id": ActionPayloadField(.string),
  "pane_id": ActionPayloadField(.string),
])

private static let paneRenamePayloadSchema = ActionPayloadSchema(fields: [
  "workspace_tab_id": ActionPayloadField(.string, required: false),
  "pane_id": ActionPayloadField(.string, required: false),
  "title": ActionPayloadField(.string),
])

private static let paneReorderPayloadSchema = ActionPayloadSchema(fields: [
  "workspace_tab_id": ActionPayloadField(.string),
  "pane_id": ActionPayloadField(.string),
  "target_index": ActionPayloadField(.number),
])

private static let paneMoveToSlotPayloadSchema = ActionPayloadSchema(fields: [
  "workspace_tab_id": ActionPayloadField(.string),
  "pane_id": ActionPayloadField(.string),
  "target_slot_id": ActionPayloadField(.string),
  "target_index": ActionPayloadField(.number, required: false),
])

private static let paneSplitWithPanePayloadSchema = ActionPayloadSchema(fields: [
  "workspace_tab_id": ActionPayloadField(.string),
  "pane_id": ActionPayloadField(.string),
  "target_slot_id": ActionPayloadField(.string),
  "edge": ActionPayloadField(.string),
])
```

For each descriptor, use category `.pane`, context `.terminalPane` for pane operations, `.workspaceTab` for tab navigation, and `.mutatesSession` for split, close, move, drag/drop, rename, clear title, maximize, and tab navigation. Use no `.mutatesExternalState`.

- [ ] **Step 5: Add default shortcuts**

Modify `IbudoStorage/Configuration/IbudoKeymap.swift` to add:

```swift
KeymapBinding(
  context: .terminalPane,
  shortcut: Shortcut("cmd-option-left"),
  value: .action("pane.focus_left", payload: [:])),
KeymapBinding(
  context: .terminalPane,
  shortcut: Shortcut("cmd-option-right"),
  value: .action("pane.focus_right", payload: [:])),
KeymapBinding(
  context: .terminalPane,
  shortcut: Shortcut("cmd-option-up"),
  value: .action("pane.focus_up", payload: [:])),
KeymapBinding(
  context: .terminalPane,
  shortcut: Shortcut("cmd-option-down"),
  value: .action("pane.focus_down", payload: [:])),
KeymapBinding(
  context: .terminalPane,
  shortcut: Shortcut("cmd-option-return"),
  value: .action("pane.toggle_maximize", payload: [:])),
KeymapBinding(
  context: .workspaceTab,
  shortcut: Shortcut("ctrl-tab"),
  value: .action("workspace_tab.next", payload: [:])),
KeymapBinding(
  context: .workspaceTab,
  shortcut: Shortcut("ctrl-shift-tab"),
  value: .action("workspace_tab.previous", payload: [:])),
```

`ShortcutKeyName.tab` and key code `48` already exist in `IbudoCore/Keymaps/KeymapContracts.swift`, so do not add a new Tab-key normalizer in this task. The keymap tests only need to prove `ctrl-tab` and `ctrl-shift-tab` validate against registered workspace-tab actions.

- [ ] **Step 6: Run action and keymap tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-actions-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneActionTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/KeymapContractTests
```

Expected: pass.

## Task 3: Runtime Handler Wiring

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

- [ ] **Step 1: Write failing handler tests**

Add tests to `RuntimeLaunchBootstrapTests` that build the runtime registry and dispatch:

```swift
func testPaneSplitRightActionDispatchesThroughRuntimeHandler() throws {
  let runtime = try RuntimeLaunchBootstrap.makeTestRuntime()
  let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
    ActionRequest(id: "pane.split_right"),
    context: runtime.commandRoutingRuntime.currentActionContext()
  )

  XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
  XCTAssertEqual(runtime.workspaceTabStore.selectedTab!.paneContents.count, 2)
}

func testPaneCloseLastPaneReturnsUnavailable() throws {
  let runtime = try RuntimeLaunchBootstrap.makeTestRuntime()
  let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
    ActionRequest(id: "pane.close"),
    context: runtime.commandRoutingRuntime.currentActionContext()
  )

  XCTAssertEqual(result, .unavailable(ActionUnavailable(
    reason: "Cannot close the last pane.",
    diagnosticCode: "last_pane_rejected"
  )))
}
```

Use the existing `RuntimeLaunchBootstrap.runtime(...)` construction pattern from `IbudoTests/RuntimeLaunchBootstrapTests.swift`; do not add a new `makeTestRuntime()` helper.

- [ ] **Step 2: Run handler tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-handlers-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
```

Expected: fail because pane handlers are still unavailable.

- [ ] **Step 3: Add handler factory**

In `RuntimeLaunchBootstrap.swift`, add a `@MainActor` factory matching the existing `WorkspaceTabActionHandlers.storeBacked(...)` pattern:

```swift
@MainActor
extension PaneActionHandlers {
  static func storeBacked(
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> PaneActionHandlers {
    PaneActionHandlers { request, context in
      guard Thread.isMainThread else {
        return paneFailure(actionID: request.id, message: "Pane actions must run on the main thread.", code: "pane_runtime_off_main_thread")
      }

      return MainActor.assumeIsolated {
        let target = PaneActionTarget.resolve(request: request, context: context, store: store)
        guard let tabID = target.tabID else {
          return paneUnavailable("No workspace tab is available.", code: "missing_workspace_tab")
        }
        guard let paneID = target.paneID else {
          return paneUnavailable("No focused pane is available.", code: "missing_focused_pane")
        }
        guard let surface = surfaceForTab(tabID) else {
          return paneUnavailable("Pane surface is not available.", code: "missing_pane_surface")
        }

        return surface.dispatchPaneAction(request, tabID: tabID, paneID: paneID, store: store)
      }
    }
  }
}
```

Implement `PaneActionTarget` as a private helper in the same file. It should read optional payload IDs first, then `context.workspaceTab?.id` and `context.focusedPane?.id`, then `store.selectedTabID` and selected tab focus.

- [ ] **Step 4: Wire built-in registry with pane handlers**

Where the runtime builds `ActionRegistry.builtIns(...)`, pass `paneActions: .storeBacked(store: workspaceTabStore, surfaceForTab: ...)`.

Create a small main-actor surface provider in `Ibudo` for `BonsplitWorkspaceTabSurface` lookup by `WorkspaceTabID`. Do not search SwiftUI views to find a surface.

- [ ] **Step 5: Run handler tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-handlers-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: pass.

## Task 4: Bonsplit Surface Operation Adapter

**Files:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

- [ ] **Step 1: Write failing adapter tests**

Add tests to `AppShellBonsplitLayoutAdapterTests`:

```swift
func testSplitRightOperationCreatesAndFocusesNewPane() {
  let harness = BonsplitWorkspaceTabSurfaceHarness()

  let result = harness.surface.performSplitRight(targetPaneContentID: "pane-1")

  XCTAssertEqual(result, .succeeded)
  XCTAssertEqual(harness.store.selectedTab!.paneContents.count, 2)
  XCTAssertEqual(harness.store.selectedTab!.focusState.focusedPaneContentID, "pane-2")
}

func testMoveToAdjacentPanePreservesPaneContentID() {
  let harness = BonsplitWorkspaceTabSurfaceHarness()
  _ = harness.surface.performSplitRight(targetPaneContentID: "pane-1")
  let movingPaneID = harness.store.selectedTab!.focusState.focusedPaneContentID!

  let result = harness.surface.performMove(direction: .left, paneContentID: movingPaneID)

  XCTAssertEqual(result, .succeeded)
  XCTAssertTrue(harness.store.selectedTab!.paneContents.contains { $0.id == movingPaneID })
}

func testRejectedDragDropDoesNotMutateMappings() {
  let harness = BonsplitWorkspaceTabSurfaceHarness(rejectDispatch: true)
  let before = harness.surface.mappedTabCount

  let result = harness.surface.performSplitWithPane(
    paneContentID: "pane-1",
    targetSlotID: "slot-1",
    edge: .right
  )

  XCTAssertEqual(result, .rejected("pane_operation_rejected"))
  XCTAssertEqual(harness.surface.mappedTabCount, before)
}
```

Use the existing test harness style in `AppShellBonsplitLayoutAdapterTests`; if helper names differ, keep the assertions and adapt the harness shape.

- [ ] **Step 2: Run adapter tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-adapter-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: fail because adapter operation methods do not exist.

- [ ] **Step 3: Add adapter result type**

Add near `BonsplitWorkspaceTabSurface`:

```swift
public enum PaneSurfaceOperationResult: Equatable, Sendable {
  case succeeded
  case unavailable(String)
  case rejected(String)
}
```

- [ ] **Step 4: Add operation methods**

Add main-actor methods to `BonsplitWorkspaceTabSurface`:

```swift
public func performSplitRight(targetPaneContentID: PaneContentID) -> PaneSurfaceOperationResult
public func performSplitDown(targetPaneContentID: PaneContentID) -> PaneSurfaceOperationResult
public func performClose(paneContentID: PaneContentID) -> PaneSurfaceOperationResult
public func performFocus(paneContentID: PaneContentID) -> PaneSurfaceOperationResult
public func performFocusAdjacent(direction: NavigationDirection, from paneContentID: PaneContentID) -> PaneSurfaceOperationResult
public func performMove(direction: NavigationDirection, paneContentID: PaneContentID) -> PaneSurfaceOperationResult
public func performMoveToSlot(paneContentID: PaneContentID, targetSlotID: PaneSlotID, targetIndex: Int?) -> PaneSurfaceOperationResult
public func performReorderInSlot(paneContentID: PaneContentID, targetIndex: Int) -> PaneSurfaceOperationResult
public func performSplitWithPane(paneContentID: PaneContentID, targetSlotID: PaneSlotID, edge: PaneSplitDropEdge) -> PaneSurfaceOperationResult
public func performToggleMaximize(paneContentID: PaneContentID) -> PaneSurfaceOperationResult
```

Use current maps:

- `tabIDMap` maps Bonsplit `TabID` to Ibudo `PaneContentID`
- `paneIDMap` maps Bonsplit `PaneID` to Ibudo `PaneSlotID`
- `selectedPaneContentID(for:)` resolves the selected Ibudo pane content in a Bonsplit pane

Each operation must call Bonsplit, reconcile snapshots, and return `.rejected("pane_operation_rejected")` if either Bonsplit or store reconciliation rejects.

- [ ] **Step 5: Add edge value**

Add this small value type in `IbudoPaneRuntime/WorkspaceTabs/PaneOperationModels.swift` because it is only needed by pane operations:

```swift
public enum PaneSplitDropEdge: String, Sendable, Codable, Equatable {
  case left
  case right
  case up
  case down

  public var splitEdge: PaneSplitEdge {
    switch self {
    case .right, .left:
      .right
    case .down, .up:
      .down
    }
  }

  public var insertsFirst: Bool {
    self == .left || self == .up
  }
}
```

- [ ] **Step 6: Run adapter tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-adapter-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: pass.

## Task 5: Bonsplit UI Hooks Dispatch Actions First

**Files:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitPaneLayoutView.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

- [ ] **Step 1: Write failing UI hook tests**

Add tests that inject a recording dispatch closure and assert action IDs:

```swift
func testTabRowSplitIconDispatchesActionBeforeSplit() {
  let recorder = ActionDispatchRecorder()
  let harness = BonsplitWorkspaceTabSurfaceHarness(dispatch: recorder.dispatch)

  harness.surface.requestSplitRightFromBonsplitButton(paneContentID: "pane-1")

  XCTAssertEqual(recorder.requests.map(\.id), ["pane.split_right"])
}

func testTabClickDispatchesPaneFocus() {
  let recorder = ActionDispatchRecorder()
  let harness = BonsplitWorkspaceTabSurfaceHarness(dispatch: recorder.dispatch)

  harness.surface.requestFocusFromBonsplitTabClick(paneContentID: "pane-1")

  XCTAssertEqual(recorder.requests.map(\.id), ["pane.focus"])
}

func testTabCloseButtonDoesNotCloseAfterRejectedDispatch() {
  let recorder = ActionDispatchRecorder(result: .unavailable(ActionUnavailable(reason: "No", diagnosticCode: "rejected")))
  let harness = BonsplitWorkspaceTabSurfaceHarness(dispatch: recorder.dispatch)

  harness.surface.requestCloseFromBonsplitTabChrome(paneContentID: "pane-1")

  XCTAssertEqual(recorder.requests.map(\.id), ["pane.close"])
  XCTAssertEqual(harness.surface.mappedTabCount, 1)
}
```

Expose a small `BonsplitPaneActionDispatching` protocol and test the adapter methods that Bonsplit closures call.

- [ ] **Step 2: Run UI hook tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-uihooks-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: fail because Bonsplit UI hooks still call Bonsplit directly.

- [ ] **Step 3: Add dispatch bridge**

Add a dispatch closure to `BonsplitWorkspaceTabSurface`:

```swift
private let dispatchAction: (ActionRequest) -> ActionDispatchResult
```

Pass it from `BonsplitPaneLayoutView` / runtime assembly. Use this for all user-triggered hooks.

- [ ] **Step 4: Route selection, close, and zoom hooks**

Update closures passed to `TabItemView` or Bonsplit delegate methods:

- tab selection: dispatch `pane.focus` with `workspace_tab_id` and `pane_id`
- pane content background tap: dispatch `pane.focus`
- close button and middle-click: dispatch `pane.close`; call Bonsplit close only inside the action handler path
- zoom button and `.toggleZoom`: dispatch `pane.toggle_maximize`

Payload example:

```swift
ActionRequest(
  id: "pane.focus",
  payload: [
    "workspace_tab_id": .string(workspaceTabID.rawValue),
    "pane_id": .string(paneContentID.rawValue),
  ]
)
```

- [ ] **Step 5: Route split buttons and drag/drop**

Update Bonsplit-visible split right/down buttons to dispatch:

```swift
ActionRequest(
  id: "pane.split_right",
  payload: [
    "workspace_tab_id": .string(workspaceTabID.rawValue),
    "pane_id": .string(paneContentID.rawValue),
  ]
)
```

Update `TabDropDelegate.performDrop`:

- same-pane reorder dispatches `pane.reorder_in_slot`
- cross-pane drop dispatches `pane.move_to_slot`

Update `UnifiedPaneDropDelegate.performDrop`:

- center drop dispatches `pane.move_to_slot`
- edge drop dispatches `pane.split_with_pane`

Do not call Bonsplit mutation APIs from these views after a rejected dispatch.

- [ ] **Step 6: Keep unsupported Bonsplit affordances out of `.04`**

Hide Bonsplit's bundled action cluster and render Ibudo-owned split controls instead. Do not mount or enable:

- New Terminal button
- New Browser button
- generic new-tab trailing drop zone
- file/URL drop handler
- bundled Bonsplit tab context menu

Ibudo-owned pane context entries can expose rename, clear title, move, and toggle maximize through registered actions when they do not mount unsupported Bonsplit entries. Keep rename out of the command palette until secondary actions and text input are designed.

- [ ] **Step 7: Run UI hook tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-uihooks-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: pass.

## Task 6: Root Search Pane Rows

**Files:**

- Create: `IbudoCommands/RootSearch/PaneRootSearchSource.swift`
- Modify: `IbudoCommands/RootSearch/RootSearchModels.swift`
- Modify: `IbudoCommands/RootSearch/RootSearchEngine.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/Commands/RootSearchEngineTests.swift`
- Test: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`

- [ ] **Step 1: Write failing pane root-search tests**

Add:

```swift
func testPaneRowsIncludePaneIndexAndTitle() {
  let source = PaneRootSearchSource()
  let rows = source.rows(context: RootSearchContext(
    query: "",
    capturedActionContext: ActionContextSnapshot(
      workspaceTab: WorkspaceTabActionContext(id: "tab-1", index: 1, title: "Tab 1"),
      focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    ),
    activeContexts: [.terminalPane],
    paletteOpen: true,
    panes: [
      PaneSearchContext(id: "pane-1", index: 1, kind: .terminal, title: "Terminal 1", workspaceTabID: "tab-1"),
      PaneSearchContext(id: "pane-2", index: 2, kind: .terminal, title: "server", workspaceTabID: "tab-1"),
    ]
  ))

  XCTAssertEqual(rows.map(\.title), ["Pane 1: Terminal 1", "Pane 2: server"])
  XCTAssertEqual(rows.first?.primaryAction.actionID, "pane.focus")
}
```

Add `panes: [PaneSearchContext] = []` to `RootSearchContext`.

- [ ] **Step 2: Run root-search tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-search-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RootSearchEngineTests
```

Expected: fail because pane search source/context does not exist.

- [ ] **Step 3: Add pane search models and source**

Add:

```swift
public struct PaneSearchContext: Equatable, Sendable {
  public let id: PaneContentID
  public let index: Int
  public let kind: PaneKind
  public let title: String
  public let workspaceTabID: WorkspaceTabID
}
```

Create `PaneRootSearchSource`:

```swift
public struct PaneRootSearchSource: Sendable {
  public init() {}

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    context.panes.map { pane in
      RootSearchRow(
        id: "pane:\(pane.id.rawValue)",
        kind: .pane,
        title: "Pane \(pane.index): \(pane.title)",
        subtitle: pane.kind.displayLabel,
        category: "Navigation",
        typeLabel: RootSearchResultKind.pane.typeLabel,
        actionID: "pane.focus",
        context: .terminalPane,
        shortcutLabel: nil,
        primaryAction: RootSearchAction(title: "Focus Pane", actionID: "pane.focus", enabled: true),
        secondaryActions: [
          RootSearchAction(title: "Close", actionID: "pane.close", enabled: true),
          RootSearchAction(title: "Split Right", actionID: "pane.split_right", enabled: true),
          RootSearchAction(title: "Split Down", actionID: "pane.split_down", enabled: true),
          RootSearchAction(title: "Toggle Maximize", actionID: "pane.toggle_maximize", enabled: true),
        ]
      )
    }
  }
}
```

Add a local label switch in `PaneRootSearchSource`:

```swift
private static func label(for kind: PaneKind) -> String {
  switch kind {
  case .terminal:
    "Terminal"
  case .sshTerminal:
    "SSH"
  case .browser:
    "Browser"
  case .filePreview:
    "File Preview"
  case .changes:
    "Changes"
  case .capturedPanel:
    "Panel"
  }
}
```

- [ ] **Step 4: Include pane source in root search**

Modify the root-search assembly to merge `ActionRootSearchSource` rows with `PaneRootSearchSource` rows. Keep action rows unchanged; drag/drop-only actions will not show as ordinary action rows because their descriptors require payload.

- [ ] **Step 5: Run root-search tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-search-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RootSearchEngineTests -only-testing:IbudoTests/ActionRootSearchSourceTests
```

Expected: pass.

## Task 7: View Menu Commands

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing View menu test**

Add a shell descriptor test:

```swift
func testViewMenuPaneCommandsAreOrdered() {
  let menu = AppShellViewMenuDescriptor.paneOperations

  XCTAssertEqual(menu.items.map(\.actionID), [
    "pane.focus_left",
    "pane.focus_right",
    "pane.focus_up",
    "pane.focus_down",
    "pane.move_left",
    "pane.move_right",
    "pane.move_up",
    "pane.move_down",
    "pane.split_right",
    "pane.split_down",
    "pane.toggle_maximize",
    "pane.rename",
    "pane.clear_title",
    "pane.close",
    "workspace_tab.previous",
    "workspace_tab.next",
    "workspace_tab.first",
    "workspace_tab.last",
  ])
}
```

- [ ] **Step 2: Run View menu test red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-menu-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: fail because menu descriptor/commands are missing.

- [ ] **Step 3: Add menu descriptor and commands**

Add a small descriptor in app shell:

```swift
struct AppShellViewMenuDescriptor: Equatable {
  struct Item: Equatable {
    let title: String
    let actionID: ActionID
  }

  static let paneOperations: [Item] = [
    Item(title: "Focus Left", actionID: "pane.focus_left"),
    Item(title: "Focus Right", actionID: "pane.focus_right"),
    Item(title: "Focus Up", actionID: "pane.focus_up"),
    Item(title: "Focus Down", actionID: "pane.focus_down"),
    Item(title: "Move Left", actionID: "pane.move_left"),
    Item(title: "Move Right", actionID: "pane.move_right"),
    Item(title: "Move Up", actionID: "pane.move_up"),
    Item(title: "Move Down", actionID: "pane.move_down"),
    Item(title: "Split Right", actionID: "pane.split_right"),
    Item(title: "Split Down", actionID: "pane.split_down"),
    Item(title: "Toggle Maximize", actionID: "pane.toggle_maximize"),
    Item(title: "Rename Pane...", actionID: "pane.rename"),
    Item(title: "Clear Pane Title", actionID: "pane.clear_title"),
    Item(title: "Close Pane", actionID: "pane.close"),
    Item(title: "Previous Tab", actionID: "workspace_tab.previous"),
    Item(title: "Next Tab", actionID: "workspace_tab.next"),
    Item(title: "First Tab", actionID: "workspace_tab.first"),
    Item(title: "Last Tab", actionID: "workspace_tab.last"),
  ]
}
```

Wire these into the native `View` menu using the app's existing command-dispatch bridge. Do not create a top-level `Pane` menu.

- [ ] **Step 4: Run View menu tests green**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-menu-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass.

## Task 8: Diagnostics And Final Verification

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/Diagnostics/PaneLifecycleTraceRecorderTests.swift`

- [ ] **Step 1: Add operation trace tests**

Add tests asserting spans for:

```text
pane.operation.split_right
pane.operation.close
pane.operation.focus
pane.operation.move
pane.operation.reorder_in_slot
pane.operation.move_to_slot
pane.operation.split_with_pane
pane.operation.rename
pane.operation.clear_title
pane.operation.toggle_maximize
workspace_tab.operation.navigate
pane.operation.failed
```

Each trace should include workspace tab ID, pane content ID, pane kind, action ID, and diagnostic code for failures. Drag/drop traces also include source slot ID, target slot ID, target index, drop edge, and no-op flag when relevant.

- [ ] **Step 2: Run diagnostics tests red**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-diagnostics-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests
```

Expected: fail for missing operation spans.

- [ ] **Step 3: Emit operation traces**

Reuse existing runtime trace recorder plumbing. Add operation span helpers in `RuntimeLaunchBootstrap.swift` or the existing pane lifecycle recorder wrapper:

```swift
private func recordPaneOperation(
  _ name: String,
  tabID: WorkspaceTabID,
  paneID: PaneContentID?,
  attributes: [String: RuntimeTraceValue] = [:]
) {
  var eventAttributes = attributes
  eventAttributes["workspace_tab.id"] = .string(tabID.rawValue)
  if let paneID {
    eventAttributes["pane.id"] = .string(paneID.rawValue)
  }
  runtimeTraceRecorder?.recordSpan(name: name, attributes: eventAttributes)
}
```

Use exact existing recorder API names from `RuntimeLaunchBootstrap.swift`; do not invent a second diagnostics system.

- [ ] **Step 4: Run focused suites**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneOperationTests -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/PaneActionTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/RootSearchEngineTests -only-testing:IbudoTests/ActionRootSearchSourceTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests
```

Expected: pass.

- [ ] **Step 5: Run full project tests**

Run:

```sh
just test
```

Expected: pass.

- [ ] **Step 6: Run full Xcode suite with explicit flags**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 7: Capture visual evidence**

Run the app locally and capture one desktop screenshot showing:

- nested panes
- renamed pane
- maximized pane and restored state checked manually
- no overlapping pane chrome, sidebar, or composer

Record the screenshot path in `docs/specs/2026-06-11-ibudo-panes-layout-04-completion.md` if completion evidence is written later.

- [ ] **Step 8: Final cleanup checks**

Run:

```sh
git diff --check
```

Expected: `git diff --check` has no output.

## Self-Review Checklist

- [ ] Every Bonsplit-visible supported mutating affordance dispatches an `ActionRequest` before mutation.
- [ ] Unsupported Bonsplit New Terminal/New Browser, file drop, generic move, close-others, pin, unread, reload, and duplicate paths are not mounted as Ibudo-visible `.04` affordances.
- [ ] Divider resize remains the only Bonsplit-owned continuous geometry exception and still reconciles through snapshots/traces.
- [ ] Drag/drop actions preserve pane content ID, display index, title override, selected state, and lifecycle identity.
- [ ] No real terminal/browser/file/Changes runtime or persistence behavior was added.
- [ ] View menu commands are under `View`, not a new `Pane` menu.
- [ ] Command palette action rows do not expose drag/drop-only actions as plain actions.
- [ ] Command palette pane rows do not expose rename until secondary actions and text input are designed.
