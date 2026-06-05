# Ibudo Panes Layout 01 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build Ibudo's first real workspace tab runtime so workspace tabs can be created, selected, renamed, closed, rendered in the shell, dispatched through registered actions, and exposed through action context.

**Architecture:** Add a focused `IbudoPaneRuntime` target for in-memory workspace-tab state and pure mutation results. Register workspace-tab actions in `IbudoCommands`, bind handlers in the app runtime, and let `IbudoAppShell` render and dispatch through action-backed state instead of hard-coded tab context. Keep Bonsplit, terminal/browser/file/changes runtime, SQLite session writes, and structural restore deferred.

**Tech Stack:** Swift 6, SwiftUI, XCTest, existing `IbudoCore`, `IbudoCommands`, `IbudoAppShell`, `IbudoDiagnostics`, `IbudoStorage`, `Ibudo`, and Xcode macOS project.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD for each task: write failing tests, run them, implement the smallest passing change, rerun.
- Run all `xcodebuild test` commands with `-enableCodeCoverage NO` to avoid the host issue with coverage gathering.
- Keep `IbudoPaneRuntime` free of SwiftUI, AppKit, Bonsplit, GRDB, WebKit, libghostty, shell commands, storage implementations, and `IbudoCommands`.
- All production UI workspace-tab mutations must dispatch registered `ActionRequest` values through `ActionDispatcher`.
- Do not write SQLite session data in this task.
- Do not implement Bonsplit, split resizing, real pane lifecycle, terminal runtime, restore, drag/drop, or full menu hierarchy.
- Run `git diff --check` before reporting completion.

## Files

Create:

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabActionContext.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`
- `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`
- `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
- `IbudoTests/Commands/WorkspaceTabActionTests.swift`
- `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- `docs/specs/2026-06-05-ibudo-panes-layout-01-completion.md` after verification

Modify:

- `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- `IbudoCommands/ActionDescriptor.swift`
- `IbudoCommands/BuiltInActions.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/CommandRoutingLaunchBootstrap.swift`
- `Ibudo/IbudoApp.swift`
- `IbudoAppShell/AppChrome/AppShellView.swift`
- `IbudoAppShell/AppChrome/AppShellRegions.swift`
- `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`
- `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- `Ibudo.xcodeproj/project.pbxproj`
- `docs/specs/2026-06-02-ibudo-task-completion.md` after verification

## File Responsibilities

| File | Responsibility |
| --- | --- |
| `WorkspaceTabModels.swift` | Workspace tab records, sidebar/composer/focus state values, display indexes, and mutation result enums. |
| `WorkspaceTabStore.swift` | Main-actor in-memory tab store with create/select/rename/close operations. |
| `WorkspaceTabActionContext.swift` | Convert selected workspace-tab state into `WorkspaceTabContext` and shell render models. |
| `WorkspaceTabTracing.swift` | Tiny tracing boundary for workspace-tab lifecycle spans without making the store depend on app runtime state. |
| `BuiltInActions.swift` | Workspace-tab action descriptors and payload schemas. |
| `RuntimeLaunchBootstrap.swift` | Retain the workspace tab store and bind action handlers. |
| `AppShellView.swift` / `AppShellRegions.swift` | Render real workspace tabs and dispatch action requests from shell controls. |

---

### Task 1: Add `IbudoPaneRuntime` Target And Pure Workspace Tab Store

**Files:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`
- Test: `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`

- [ ] **Step 1: Write failing store tests**

Create `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`:

```swift
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class WorkspaceTabStoreTests: XCTestCase {
  func testDefaultStoreCreatesOneSelectedWorkspaceTab() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.tabs.count, 1)
    XCTAssertEqual(store.selectedTabID, store.tabs[0].id)
    XCTAssertEqual(store.tabs[0].displayIndex, 1)
    XCTAssertEqual(store.tabs[0].effectiveTitle, "Tab 1")
    XCTAssertEqual(store.tabs[0].paneContents.count, 1)
    XCTAssertEqual(store.tabs[0].paneContents[0].kind, .terminal)
  }

  func testCreateTabAllocatesStableIDAndSelectsNewTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let result = store.createTab()

    XCTAssertEqual(result, .created(WorkspaceTabID("tab-2")))
    XCTAssertEqual(store.tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testSelectTabRestoresIndependentSidebarState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    store.updateSidebarMode(.git, for: "tab-2")
    _ = store.selectTab("tab-1")

    XCTAssertEqual(store.selectedTab?.sidebarState.activeMode, .files)

    _ = store.selectTab("tab-2")

    XCTAssertEqual(store.selectedTab?.sidebarState.activeMode, .git)
  }

  func testRenameRejectsEmptyTitles() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.renameTab(store.selectedTabID, title: "   "), .invalidTitle)
    XCTAssertEqual(store.selectedTab?.effectiveTitle, "Tab 1")
  }

  func testCloseSelectedTabSelectsNearestSurvivor() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    XCTAssertEqual(store.selectedTabID, "tab-3")
    XCTAssertEqual(store.closeTab("tab-3"), .closed(selectedTabID: "tab-2"))
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testCloseLastTabIsRejected() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.closeTab(store.selectedTabID), .lastTabRejected)
    XCTAssertEqual(store.tabs.count, 1)
  }
}
```

Add this test to `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`:

```swift
func testPaneRuntimeBoundaryStaysBelowCommandsShellAndStorage() {
  let paneRuntime = ModuleBoundaryDescriptor.futureModules.first { $0.id == .paneRuntime }

  XCTAssertEqual(paneRuntime?.allowedDependencies, [.core])
  XCTAssertTrue(paneRuntime?.forbiddenDependencies.contains(.appShell) == true)
  XCTAssertTrue(paneRuntime?.forbiddenDependencies.contains(.commands) == true)
  XCTAssertTrue(paneRuntime?.forbiddenDependencies.contains(.storage) == true)
  XCTAssertTrue(paneRuntime?.forbiddenDependencies.contains(.sqlite) == true)
  XCTAssertTrue(paneRuntime?.forbiddenDependencies.contains(.webKit) == true)
  XCTAssertTrue(paneRuntime?.forbiddenDependencies.contains(.externalProcess) == true)
}
```

- [ ] **Step 2: Run red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-store-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/ModuleBoundaryDescriptorTests/testPaneRuntimeBoundaryStaysBelowCommandsShellAndStorage
```

Expected: fail because `IbudoPaneRuntime` and workspace tab types do not exist.

- [ ] **Step 3: Add models and store**

Create `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`:

```swift
import Foundation
import IbudoCore

public struct WorkspaceTabRecord: Equatable, Sendable, Identifiable {
  public let id: WorkspaceTabID
  public let displayIndex: Int
  public var userTitleOverride: String?
  public var fallbackTitle: String
  public var layoutState: WorkspaceTabLayoutState
  public var paneContents: [PaneContentRecord]
  public var composerState: ComposerTabState
  public var sidebarState: RightSidebarTabState
  public var focusState: WorkspaceTabFocusState
  public var createdAt: Date
  public var updatedAt: Date

  public var effectiveTitle: String {
    userTitleOverride ?? fallbackTitle
  }
}

public struct WorkspaceTabLayoutState: Equatable, Sendable {
  public var rootSlotID: PaneSlotID

  public static func pending(slotID: PaneSlotID) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(rootSlotID: slotID)
  }
}

public struct PaneContentRecord: Equatable, Sendable, Identifiable {
  public let id: PaneContentID
  public let displayIndex: Int
  public var kind: PaneKind
  public var titleOverride: String?
  public var fallbackTitle: String

  public var effectiveTitle: String {
    titleOverride ?? fallbackTitle
  }
}

public struct ComposerTabState: Equatable, Sendable {
  public var draft: String
  public var isExpanded: Bool

  public static let empty = ComposerTabState(draft: "", isExpanded: false)
}

public struct RightSidebarTabState: Equatable, Sendable {
  public var isVisible: Bool
  public var activeMode: PanelModeID
  public var modeWidths: [PanelModeID: Double]

  public static let `default` = RightSidebarTabState(
    isVisible: true,
    activeMode: .files,
    modeWidths: [:]
  )
}

public struct WorkspaceTabFocusState: Equatable, Sendable {
  public var focusedPaneContentID: PaneContentID?
  public var lastFocusedTerminalLikePaneContentID: PaneContentID?
  public var focusHistory: [PaneContentID]

  public static let empty = WorkspaceTabFocusState(
    focusedPaneContentID: nil,
    lastFocusedTerminalLikePaneContentID: nil,
    focusHistory: []
  )
}

public enum WorkspaceTabCreateResult: Equatable, Sendable {
  case created(WorkspaceTabID)
}

public enum WorkspaceTabSelectResult: Equatable, Sendable {
  case selected(WorkspaceTabID)
  case notFound
}

public enum WorkspaceTabRenameResult: Equatable, Sendable {
  case renamed(WorkspaceTabID)
  case notFound
  case invalidTitle
}

public enum WorkspaceTabCloseResult: Equatable, Sendable {
  case closed(selectedTabID: WorkspaceTabID)
  case notFound
  case lastTabRejected
}
```

Create `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`:

```swift
import Foundation
import IbudoCore

public struct WorkspaceTabIDGenerator: Sendable {
  private let makeID: @Sendable (Int) -> WorkspaceTabID

  public init(makeID: @escaping @Sendable (Int) -> WorkspaceTabID) {
    self.makeID = makeID
  }

  public func id(for index: Int) -> WorkspaceTabID {
    makeID(index)
  }

  public static let uuid = WorkspaceTabIDGenerator { _ in
    WorkspaceTabID(UUID().uuidString)
  }

  public static func deterministic(prefix: String) -> WorkspaceTabIDGenerator {
    WorkspaceTabIDGenerator { index in WorkspaceTabID("\(prefix)-\(index)") }
  }
}

@MainActor
public final class WorkspaceTabStore {
  public private(set) var tabs: [WorkspaceTabRecord]
  public private(set) var selectedTabID: WorkspaceTabID

  private var nextDisplayIndex: Int
  private let idGenerator: WorkspaceTabIDGenerator

  public init(
    idGenerator: WorkspaceTabIDGenerator = .uuid,
    now: Date = Date()
  ) {
    self.idGenerator = idGenerator
    let firstTab = Self.makeTab(displayIndex: 1, idGenerator: idGenerator, now: now)
    tabs = [firstTab]
    selectedTabID = firstTab.id
    nextDisplayIndex = 2
  }

  public var selectedTab: WorkspaceTabRecord? {
    tabs.first { $0.id == selectedTabID }
  }

  @discardableResult
  public func createTab(now: Date = Date()) -> WorkspaceTabCreateResult {
    let tab = Self.makeTab(displayIndex: nextDisplayIndex, idGenerator: idGenerator, now: now)
    nextDisplayIndex += 1

    let insertionIndex = selectedTabIndex.map { $0 + 1 } ?? tabs.count
    tabs.insert(tab, at: min(insertionIndex, tabs.count))
    selectedTabID = tab.id
    return .created(tab.id)
  }

  @discardableResult
  public func selectTab(_ id: WorkspaceTabID, now: Date = Date()) -> WorkspaceTabSelectResult {
    guard updateTab(id, now: now, mutate: { _ in }) else {
      return .notFound
    }
    selectedTabID = id
    return .selected(id)
  }

  @discardableResult
  public func renameTab(_ id: WorkspaceTabID, title: String, now: Date = Date()) -> WorkspaceTabRenameResult {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .invalidTitle
    }
    guard updateTab(id, now: now, mutate: { tab in
      tab.userTitleOverride = trimmed
    }) else {
      return .notFound
    }
    return .renamed(id)
  }

  @discardableResult
  public func closeTab(_ id: WorkspaceTabID) -> WorkspaceTabCloseResult {
    guard tabs.count > 1 else {
      return .lastTabRejected
    }
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .notFound
    }

    tabs.remove(at: index)
    if selectedTabID == id {
      selectedTabID = tabs[min(index, tabs.count - 1)].id
    }
    return .closed(selectedTabID: selectedTabID)
  }

  public func updateSidebarMode(_ mode: PanelModeID, for id: WorkspaceTabID, now: Date = Date()) {
    _ = updateTab(id, now: now) { tab in
      tab.sidebarState.activeMode = mode
    }
  }

  private var selectedTabIndex: Int? {
    tabs.firstIndex { $0.id == selectedTabID }
  }

  private func updateTab(
    _ id: WorkspaceTabID,
    now: Date,
    mutate: (inout WorkspaceTabRecord) -> Void
  ) -> Bool {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return false
    }
    mutate(&tabs[index])
    tabs[index].updatedAt = now
    return true
  }

  private static func makeTab(
    displayIndex: Int,
    idGenerator: WorkspaceTabIDGenerator,
    now: Date
  ) -> WorkspaceTabRecord {
    let tabID = idGenerator.id(for: displayIndex)
    let paneID = PaneContentID("\(tabID.rawValue)-pane-1")
    let slotID = PaneSlotID("\(tabID.rawValue)-slot-1")
    return WorkspaceTabRecord(
      id: tabID,
      displayIndex: displayIndex,
      userTitleOverride: nil,
      fallbackTitle: "Tab \(displayIndex)",
      layoutState: .pending(slotID: slotID),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .terminal,
          titleOverride: nil,
          fallbackTitle: "Terminal"
        )
      ],
      composerState: .empty,
      sidebarState: .default,
      focusState: .empty,
      createdAt: now,
      updatedAt: now
    )
  }
}
```

- [ ] **Step 4: Update module boundary descriptor**

Modify the `paneRuntime` descriptor in `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`:

```swift
ModuleBoundaryDescriptor(
  id: .paneRuntime,
  allowedDependencies: [.core],
  forbiddenDependencies: [.appShell, .commands, .storage, .sqlite, .webKit, .externalProcess]
)
```

- [ ] **Step 5: Add target membership**

Modify `Ibudo.xcodeproj/project.pbxproj` so:

- `IbudoPaneRuntime` is a framework target.
- `WorkspaceTabModels.swift` and `WorkspaceTabStore.swift` are members of `IbudoPaneRuntime`.
- `IbudoPaneRuntime` links `IbudoCore`.
- `IbudoTests` links `IbudoPaneRuntime`.
- The app scheme builds the target.

- [ ] **Step 6: Run green tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-store-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/ModuleBoundaryDescriptorTests/testPaneRuntimeBoundaryStaysBelowCommandsShellAndStorage
```

Expected: pass.

---

### Task 2: Derive Action Context From Selected Workspace Tab

**Files:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabActionContext.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`

- [ ] **Step 1: Write failing action-context tests**

Create `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class WorkspaceTabActionContextTests: XCTestCase {
  func testSelectedTabContextUsesCurrentTitleAndIndex() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.renameTab("tab-1", title: "API")

    let context = store.selectedWorkspaceTabContext()

    XCTAssertEqual(context, WorkspaceTabContext(id: "tab-1", index: 1, title: "API"))
  }

  func testActionContextIncludesActivePanelMode() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    store.updateSidebarMode(.git, for: "tab-1")

    let snapshot = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(snapshot.focusedWindowID, "window-1")
    XCTAssertEqual(snapshot.workspaceTab?.id, "tab-1")
    XCTAssertEqual(snapshot.workspaceTab?.title, "Tab 1")
    XCTAssertEqual(snapshot.activePanelMode, .git)
    XCTAssertNil(snapshot.focusedPane)
    XCTAssertNil(snapshot.lastTerminalLikePane)
  }
}
```

- [ ] **Step 2: Run red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-context-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionContextTests
```

Expected: fail because context helpers do not exist.

- [ ] **Step 3: Implement context helpers**

Create `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabActionContext.swift`:

```swift
import Foundation
import IbudoCommands
import IbudoCore

@MainActor
public extension WorkspaceTabStore {
  func selectedWorkspaceTabContext() -> WorkspaceTabContext? {
    selectedTab.map { tab in
      WorkspaceTabContext(
        id: tab.id,
        index: tab.displayIndex,
        title: tab.effectiveTitle
      )
    }
  }

  func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspaceTab: selectedWorkspaceTabContext(),
      focusedPane: nil,
      lastTerminalLikePane: nil,
      activePanelMode: selectedTab?.sidebarState.activeMode
    )
  }
}
```

- [ ] **Step 4: Run green tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-context-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionContextTests
```

Expected: pass.

---

### Task 3: Register Workspace Tab Actions And Runtime Handlers

**Files:**

- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/Commands/WorkspaceTabActionTests.swift`
- Test: `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing action tests**

Create `IbudoTests/Commands/WorkspaceTabActionTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class WorkspaceTabActionTests: XCTestCase {
  func testBuiltInsRegisterWorkspaceTabActions() throws {
    let registry = try ActionRegistry.builtIns()

    XCTAssertEqual(registry.descriptor(for: "workspace_tab.create")?.category, .workspaceTab)
    XCTAssertEqual(registry.descriptor(for: "workspace_tab.select")?.payloadSchema.fields["workspace_tab_id"]?.valueType, .string)
    XCTAssertEqual(registry.descriptor(for: "workspace_tab.rename")?.payloadSchema.fields["title"]?.valueType, .string)
    XCTAssertEqual(registry.descriptor(for: "workspace_tab.close")?.sideEffects.contains(.mutatesSession), true)
  }

  func testRuntimeCreateActionCreatesAndSelectsTab() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = try ActionRegistry.builtIns(shellActions: .unavailable, workspaceTabActions: .storeBacked(store))
    let dispatcher = ActionDispatcher(registry: registry)

    let result = dispatcher.dispatch(ActionRequest(id: "workspace_tab.create"), context: store.actionContext())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testRuntimeCloseLastTabReturnsUnavailableDiagnostic() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = try ActionRegistry.builtIns(shellActions: .unavailable, workspaceTabActions: .storeBacked(store))
    let dispatcher = ActionDispatcher(registry: registry)

    let result = dispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-1")]),
      context: store.actionContext()
    )

    XCTAssertEqual(
      result,
      .unavailable(ActionUnavailable(
        reason: "Cannot close the last workspace tab.",
        diagnosticCode: "last_workspace_tab"
      ))
    )
  }
}
```

- [ ] **Step 2: Run red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-actions-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionTests
```

Expected: fail because workspace-tab action category and handlers do not exist.

- [ ] **Step 3: Add action category and handlers**

Modify `IbudoCommands/ActionDescriptor.swift`:

```swift
public enum ActionCategory: String, CaseIterable, Sendable {
  case commandPalette = "Command Palette"
  case settings = "Settings"
  case workspaceTab = "Workspace Tab"
  case pane = "Pane"
  case terminal = "Terminal"
  case git = "Git"
  case diagnostics = "Diagnostics"
  case system = "System"
}
```

Add a new `WorkspaceTabActionHandlers` type in `IbudoCommands/BuiltInActions.swift` or a focused sibling file if the implementation keeps files smaller:

```swift
public struct WorkspaceTabActionHandlers: Sendable {
  public let create: ActionHandler
  public let select: ActionHandler
  public let rename: ActionHandler
  public let close: ActionHandler

  public static let unavailable = WorkspaceTabActionHandlers(
    create: { _, _ in .unavailable(ActionUnavailable(reason: "Workspace tab runtime is not available.", diagnosticCode: "missing_workspace_tab_runtime")) },
    select: { _, _ in .unavailable(ActionUnavailable(reason: "Workspace tab runtime is not available.", diagnosticCode: "missing_workspace_tab_runtime")) },
    rename: { _, _ in .unavailable(ActionUnavailable(reason: "Workspace tab runtime is not available.", diagnosticCode: "missing_workspace_tab_runtime")) },
    close: { _, _ in .unavailable(ActionUnavailable(reason: "Workspace tab runtime is not available.", diagnosticCode: "missing_workspace_tab_runtime")) }
  )
}
```

Update `ActionRegistry.builtIns` signatures:

```swift
public static func builtIns() throws -> ActionRegistry {
  try builtIns(shellActions: .unavailable, workspaceTabActions: .unavailable)
}

public static func builtIns(
  shellActions: ShellActionHandlers,
  workspaceTabActions: WorkspaceTabActionHandlers = .unavailable
) throws -> ActionRegistry {
  try ActionRegistry(descriptors: BuiltInActions.descriptors(
    shellActions: shellActions,
    workspaceTabActions: workspaceTabActions
  ))
}
```

Add workspace-tab descriptors:

```swift
private static func workspaceTabDescriptors(_ handlers: WorkspaceTabActionHandlers) -> [ActionDescriptor] {
  [
    descriptor(
      id: "workspace_tab.create",
      title: "New Workspace Tab",
      category: .workspaceTab,
      context: .workspace,
      sideEffects: [.mutatesSession],
      availability: { _ in .available },
      handler: handlers.create
    ),
    descriptor(
      id: "workspace_tab.select",
      title: "Select Workspace Tab",
      category: .workspaceTab,
      context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: ["workspace_tab_id": ActionPayloadField(.string)]),
      availability: { _ in .available },
      handler: handlers.select
    ),
    descriptor(
      id: "workspace_tab.rename",
      title: "Rename Workspace Tab",
      category: .workspaceTab,
      context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: [
        "workspace_tab_id": ActionPayloadField(.string),
        "title": ActionPayloadField(.string),
      ]),
      sideEffects: [.mutatesSession],
      availability: { _ in .available },
      handler: handlers.rename
    ),
    descriptor(
      id: "workspace_tab.close",
      title: "Close Workspace Tab",
      category: .workspaceTab,
      context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: ["workspace_tab_id": ActionPayloadField(.string)]),
      sideEffects: [.mutatesSession],
      availability: { _ in .available },
      handler: handlers.close
    ),
  ]
}
```

- [ ] **Step 4: Add store-backed handlers in app runtime**

Create the app-target adapter in `Ibudo/RuntimeLaunchBootstrap.swift`:

```swift
@MainActor
extension WorkspaceTabActionHandlers {
  static func storeBacked(_ store: WorkspaceTabStore) -> WorkspaceTabActionHandlers {
    WorkspaceTabActionHandlers(
      create: { _, _ in
        mainActorResult {
          _ = store.createTab()
          return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
        }
      },
      select: { request, _ in
        mainActorResult {
          guard let id = request.stringPayload("workspace_tab_id") else {
            return .failed(Self.failure(actionID: request.id, code: "missing_workspace_tab_id", message: "Missing workspace tab ID."))
          }
          switch store.selectTab(WorkspaceTabID(id)) {
          case .selected:
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          case .notFound:
            return .unavailable(ActionUnavailable(reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found"))
          }
        }
      },
      rename: { request, _ in
        mainActorResult {
          guard let id = request.stringPayload("workspace_tab_id") else {
            return .failed(Self.failure(actionID: request.id, code: "missing_workspace_tab_id", message: "Missing workspace tab ID."))
          }
          guard let title = request.stringPayload("title") else {
            return .failed(Self.failure(actionID: request.id, code: "missing_workspace_tab_title", message: "Missing workspace tab title."))
          }
          switch store.renameTab(WorkspaceTabID(id), title: title) {
          case .renamed:
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          case .notFound:
            return .unavailable(ActionUnavailable(reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found"))
          case .invalidTitle:
            return .unavailable(ActionUnavailable(reason: "Workspace tab title cannot be empty.", diagnosticCode: "invalid_workspace_tab_title"))
          }
        }
      },
      close: { request, _ in
        mainActorResult {
          guard let id = request.stringPayload("workspace_tab_id") else {
            return .failed(Self.failure(actionID: request.id, code: "missing_workspace_tab_id", message: "Missing workspace tab ID."))
          }
          switch store.closeTab(WorkspaceTabID(id)) {
          case .closed:
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          case .notFound:
            return .unavailable(ActionUnavailable(reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found"))
          case .lastTabRejected:
            return .unavailable(ActionUnavailable(reason: "Cannot close the last workspace tab.", diagnosticCode: "last_workspace_tab"))
          }
        }
      }
    )
  }

  private static func mainActorResult(
    _ operation: @escaping @MainActor @Sendable () -> ActionDispatchResult
  ) -> ActionDispatchResult {
    guard Thread.isMainThread else {
      return .failed(Self.failure(
        actionID: "workspace_tab.runtime",
        code: "workspace_tab_action_off_main_actor",
        message: "Workspace tab actions must run on the main actor."
      ))
    }
    return MainActor.assumeIsolated(operation)
  }

  private static func failure(actionID: ActionID, code: String, message: String) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .system,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: code
      )
    )
  }
}

private extension ActionRequest {
  func stringPayload(_ key: String) -> String? {
    guard case .string(let value) = payload[key] else {
      return nil
    }
    return value
  }
}
```

- [ ] **Step 5: Run action tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-actions-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionTests -only-testing:IbudoTests/BuiltInActionCatalogTests
```

Expected: pass.

---

### Task 4: Wire Workspace Tab Runtime Into App Launch And Route Context

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`

- [ ] **Step 1: Write failing runtime wiring tests**

Add tests to `IbudoTests/RuntimeLaunchBootstrapTests.swift`:

```swift
@MainActor
func testRuntimeRetainsWorkspaceTabStoreAndDispatchesWorkspaceTabActions() throws {
  let runtime = try RuntimeLaunchBootstrap.bootstrapForTesting(
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )

  let result = runtime.actionDispatcher.dispatch(
    ActionRequest(id: "workspace_tab.create"),
    context: runtime.workspaceTabStore.actionContext(focusedWindowID: "window-1")
  )

  XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
  XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
}

@MainActor
func testRuntimeRouteContextReflectsSelectedWorkspaceTab() throws {
  let runtime = try RuntimeLaunchBootstrap.bootstrapForTesting(
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )
  _ = runtime.workspaceTabStore.createTab()

  let context = runtime.currentActionContext(focusedWindowID: "window-1")

  XCTAssertEqual(context.workspaceTab?.id, "tab-2")
  XCTAssertEqual(context.workspaceTab?.index, 2)
}
```

Add a route-context test to `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`:

```swift
@MainActor
func testInstalledRouteContextUsesWorkspaceTabRuntime() throws {
  let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  _ = store.createTab()

  AppShellRouteContextProvider.currentActionContext = {
    store.actionContext(focusedWindowID: "window-1")
  }

  let context = try XCTUnwrap(AppShellRouteContextProvider.currentActionContext?())

  XCTAssertEqual(context.workspaceTab?.id, "tab-2")
  XCTAssertEqual(context.focusedWindowID, "window-1")
}
```

- [ ] **Step 2: Run red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-runtime-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testRuntimeRetainsWorkspaceTabStoreAndDispatchesWorkspaceTabActions -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testRuntimeRouteContextReflectsSelectedWorkspaceTab -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests/testInstalledRouteContextUsesWorkspaceTabRuntime
```

Expected: fail because runtime does not retain `WorkspaceTabStore`.

- [ ] **Step 3: Extend runtime container**

Modify the retained runtime type in `Ibudo/RuntimeLaunchBootstrap.swift` so it includes:

```swift
@MainActor
public final class IbudoRuntime {
  public let workspaceTabStore: WorkspaceTabStore
  public let actionDispatcher: ActionDispatcher

  public func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    workspaceTabStore.actionContext(focusedWindowID: focusedWindowID)
  }
}
```

Keep existing runtime fields for configuration, database, command routing, usage store, activity store, trace recorder, and command palette controller. Add `workspaceTabStore` rather than replacing those fields.

- [ ] **Step 4: Build registry with workspace-tab handlers**

In runtime assembly, create the store before the registry:

```swift
let workspaceTabStore = WorkspaceTabStore()
let registry = try ActionRegistry.builtIns(
  shellActions: shellActions,
  workspaceTabActions: .storeBacked(workspaceTabStore)
)
let dispatcher = ActionDispatcher(registry: registry)
```

Install route context:

```swift
AppShellRouteContextProvider.currentActionContext = {
  workspaceTabStore.actionContext(focusedWindowID: "main-window")
}
```

Use the existing focused-window mechanism if a better window ID is already available. Do not invent multi-window support.

- [ ] **Step 5: Run runtime tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-runtime-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Expected: pass.

---

### Task 5: Render Real Workspace Tabs In The App Shell

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

- [ ] **Step 1: Write failing shell tests**

Create `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`:

```swift
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@MainActor
final class AppShellWorkspaceTabIntegrationTests: XCTestCase {
  func testWorkspaceTabStripModelRendersRuntimeTabs() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.renameTab("tab-2", title: "API")

    let model = WorkspaceTabStripModel(store: store)

    XCTAssertEqual(model.tabs.map(\.title), ["Tab 1", "API"])
    XCTAssertEqual(model.selectedTabID, "tab-2")
  }

  func testTabStripCreateDispatchesRegisteredAction() {
    var requests: [ActionRequest] = []
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let model = WorkspaceTabStripModel(store: store)

    model.createTab(dispatch: { request in
      requests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })

    XCTAssertEqual(requests, [ActionRequest(id: "workspace_tab.create")])
  }

  func testTabStripSelectDispatchesPayloadAction() {
    var requests: [ActionRequest] = []
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let model = WorkspaceTabStripModel(store: store)

    model.selectTab("tab-1", dispatch: { request in
      requests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })

    XCTAssertEqual(
      requests,
      [ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-1")])]
    )
  }
}
```

- [ ] **Step 2: Run red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-shell-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: fail because shell tab model does not exist.

- [ ] **Step 3: Add shell tab model**

Add focused render/dispatch values in `IbudoAppShell/AppChrome/AppChromeDescriptors.swift` or a small sibling file:

```swift
public struct WorkspaceTabStripItem: Equatable, Identifiable {
  public let id: WorkspaceTabID
  public let index: Int
  public let title: String
  public let isSelected: Bool
}

@MainActor
public struct WorkspaceTabStripModel: Equatable {
  public let tabs: [WorkspaceTabStripItem]
  public let selectedTabID: WorkspaceTabID

  public init(store: WorkspaceTabStore) {
    selectedTabID = store.selectedTabID
    tabs = store.tabs.map { tab in
      WorkspaceTabStripItem(
        id: tab.id,
        index: tab.displayIndex,
        title: tab.effectiveTitle,
        isSelected: tab.id == store.selectedTabID
      )
    }
  }

  public func createTab(dispatch: (ActionRequest) -> ActionDispatchResult) {
    _ = dispatch(ActionRequest(id: "workspace_tab.create"))
  }

  public func selectTab(_ id: WorkspaceTabID, dispatch: (ActionRequest) -> ActionDispatchResult) {
    _ = dispatch(ActionRequest(
      id: "workspace_tab.select",
      payload: ["workspace_tab_id": .string(id.rawValue)]
    ))
  }
}
```

- [ ] **Step 4: Update shell views**

Modify `AppShellView` to receive runtime dependencies:

```swift
struct AppShellView: View {
  private let workspaceTabStore: WorkspaceTabStore
  private let dispatchAction: @MainActor (ActionRequest) -> ActionDispatchResult

  init(
    workspaceTabStore: WorkspaceTabStore,
    commandPaletteController: CommandPaletteController? = nil,
    dispatchAction: @escaping @MainActor (ActionRequest) -> ActionDispatchResult
  ) {
    self.workspaceTabStore = workspaceTabStore
    self.commandPaletteController = commandPaletteController
    self.dispatchAction = dispatchAction
  }
}
```

Update `WorkspaceTabStripView` so it takes `WorkspaceTabStripModel` and dispatch closures. Keep the existing visual style and replace hard-coded tab labels with model values. Add a small create button if the current tab strip lacks one; use a concise plus icon if available in current style.

Keep `PaneCanvasView` pending-state text. Do not render fake terminal output.

- [ ] **Step 5: Wire app launch into shell**

Modify `Ibudo/IbudoApp.swift` or current root assembly so `MainWindowView` / `AppShellView` receives:

```swift
runtime.workspaceTabStore
runtime.commandPaletteController
{ request in
  runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext(focusedWindowID: "main-window"))
}
```

Preserve existing command palette overlay behavior.

- [ ] **Step 6: Run shell tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-shell-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/AppChromeDescriptorTests -only-testing:IbudoTests/CommandPaletteOverlayTests
```

Expected: pass.

---

### Task 6: Add Workspace Tab Traces And Failed Activity Event Context

**Files:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing trace/activity tests**

Add to `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`:

```swift
func testWorkspaceTabMutationsEmitTraceEventsWhenRecorderExists() {
  let recorder = RecordingWorkspaceTabLifecycleRecorder()
  let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"), lifecycleRecorder: recorder)

  _ = store.createTab()
  _ = store.renameTab("tab-2", title: "API")
  _ = store.selectTab("tab-1")
  _ = store.closeTab("tab-2")

  XCTAssertEqual(recorder.events.map(\.name), ["create", "rename", "select", "close"])
  XCTAssertEqual(recorder.events.map(\.tabID), ["tab-2", "tab-2", "tab-1", "tab-2"])
}

private final class RecordingWorkspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording {
  var events: [(name: String, tabID: WorkspaceTabID)] = []

  func recordCreate(tabID: WorkspaceTabID) { events.append(("create", tabID)) }
  func recordSelect(tabID: WorkspaceTabID) { events.append(("select", tabID)) }
  func recordRename(tabID: WorkspaceTabID) { events.append(("rename", tabID)) }
  func recordClose(tabID: WorkspaceTabID) { events.append(("close", tabID)) }
}
```

Add to `IbudoTests/RuntimeLaunchBootstrapTests.swift`:

```swift
@MainActor
func testFailedWorkspaceTabDispatchActivityIncludesWorkspaceTabContext() throws {
  let runtime = try RuntimeLaunchBootstrap.bootstrapForTesting(
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )

  _ = runtime.actionDispatcher.dispatch(
    ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-1")]),
    context: runtime.currentActionContext(focusedWindowID: "window-1")
  )

  let events = try runtime.activityEventStore.recent(limit: 10)
  let event = try XCTUnwrap(events.first { $0.draft.diagnosticCode == "last_workspace_tab" })

  XCTAssertEqual(event.draft.context.workspaceTabID, "tab-1")
  XCTAssertNotNil(event.draft.traceID)
  XCTAssertNotNil(event.draft.spanID)
}
```

- [ ] **Step 2: Run red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-trace-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests/testWorkspaceTabMutationsEmitTraceEventsWhenRecorderExists -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testFailedWorkspaceTabDispatchActivityIncludesWorkspaceTabContext
```

Expected: fail because tracing hooks and activity context mapping are missing.

- [ ] **Step 3: Add trace protocol**

Create `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`:

```swift
import IbudoCore

public protocol WorkspaceTabLifecycleRecording: AnyObject {
  func recordCreate(tabID: WorkspaceTabID)
  func recordSelect(tabID: WorkspaceTabID)
  func recordRename(tabID: WorkspaceTabID)
  func recordClose(tabID: WorkspaceTabID)
}
```

Update `WorkspaceTabStore` init:

```swift
private weak var lifecycleRecorder: WorkspaceTabLifecycleRecording?

public init(
  idGenerator: WorkspaceTabIDGenerator = .uuid,
  lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
  now: Date = Date()
) {
  self.lifecycleRecorder = lifecycleRecorder
  ...
}
```

Call recorder methods only after successful mutations.

- [ ] **Step 4: Bridge to runtime trace recorder**

In the app target, add an adapter that starts spans named:

```text
workspace_tab.lifecycle.create
workspace_tab.lifecycle.select
workspace_tab.lifecycle.rename
workspace_tab.lifecycle.close
```

Attributes:

```text
workspace_tab.id
```

Keep this adapter in `Ibudo`, not `IbudoPaneRuntime`, if direct use of `IbudoDiagnostics.RuntimeTraceRecorder` would complicate target dependencies.

- [ ] **Step 5: Ensure failed action Activity Events carry workspace tab context**

Update the existing command dispatch activity append path so it maps:

```swift
ActivityEventContext(
  workspaceTabID: context.workspaceTab?.id,
  paneID: context.focusedPane?.id,
  paneIndexAtCreation: context.focusedPane?.index,
  paneKind: context.focusedPane?.kind,
  paneTitle: context.focusedPane?.title,
  cwd: context.focusedPane?.localCWD,
  repoPath: context.repo?.root,
  scopeType: .tab,
  scopeID: context.workspaceTab?.id.rawValue
)
```

Do this for failed, unavailable, and confirmation-blocked dispatch records already recorded by activity infrastructure. Do not record Activity Events for normal successful tab create/select/rename/close.

- [ ] **Step 6: Run trace/activity tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-trace-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests/testWorkspaceTabMutationsEmitTraceEventsWhenRecorderExists -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testFailedWorkspaceTabDispatchActivityIncludesWorkspaceTabContext -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass.

---

### Task 7: Final Verification And Completion Docs

**Files:**

- Create: `docs/specs/2026-06-05-ibudo-panes-layout-01-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Run focused pane-layout verification**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-focused-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/WorkspaceTabActionContextTests -only-testing:IbudoTests/WorkspaceTabActionTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 2: Run command/runtime regression verification**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-command-runtime-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/CommandPaletteControllerTests
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 3: Run full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-full-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: `** TEST SUCCEEDED **`. If the macOS host exits before XCTest connects, record the exact failure and rerun the focused suites above with a fresh derived data path before reporting.

- [ ] **Step 4: Run app build**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-build-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 5: Run hygiene checks**

Run:

```bash
just format
just lint
git diff --check
```

Expected:

- `just format` completes.
- `just lint` exits 0. Existing non-serious warnings are acceptable if present.
- `git diff --check` prints no output.

- [ ] **Step 6: Write completion evidence**

Create `docs/specs/2026-06-05-ibudo-panes-layout-01-completion.md`:

```markdown
# Ibudo Panes Layout 01 Completion Evidence

Date: 2026-06-05

Implemented `panes-layout.01: Workspace Tab Model`.

## Scope Completed

- Added `IbudoPaneRuntime` as the in-memory workspace tab runtime target.
- Added workspace tab records, display indexes, title overrides, placeholder layout state, pane content records, composer state, sidebar state, and focus state.
- Added create, select, rename, and close behavior with typed mutation results.
- Registered `workspace_tab.create`, `workspace_tab.select`, `workspace_tab.rename`, and `workspace_tab.close` actions.
- Wired runtime action handlers through `ActionDispatcher`.
- Replaced hard-coded shell workspace-tab action context with selected tab runtime context.
- Rendered real workspace tabs in the shell while keeping pane canvas runtime-pending.
- Added workspace-tab mutation traces and failed/blocked dispatch activity context.

## Verification

```text
<paste focused pane-layout command and result>
<paste command/runtime command and result>
<paste full test command and result>
<paste build command and result>
<paste format/lint/diff hygiene results>
```

## Scope Confirmation

No Bonsplit integration, split tree runtime, terminal runtime, browser runtime, file preview runtime, Changes pane runtime, SQLite session writes, structural restore, multiple workspace creation, drag/drop, or full menu hierarchy was added.
```

- [ ] **Step 7: Update task completion tracker**

In `docs/specs/2026-06-02-ibudo-task-completion.md`, change `panes-layout.01` to complete:

```markdown
| `panes-layout.01` | Workspace Tab Model | Panes and Layout | Complete | `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md`; `docs/plans/2026-06-05-ibudo-panes-layout-01.md`; `docs/specs/2026-06-05-ibudo-panes-layout-01-completion.md` |
```

---

## Self-Review

- Spec coverage: the plan covers in-memory workspace tab runtime, action-backed mutations, shell rendering, action context, diagnostics/activity behavior, tests, and explicit exclusions.
- Scope check: the plan does not implement Bonsplit, terminal runtime, pane lifecycle beyond placeholder records, SQLite session writes, restore, multiple workspaces, drag/drop, or full menus.
- Type consistency: action IDs use `workspace_tab.*`; payload keys use `workspace_tab_id` and `title`; model IDs use existing `WorkspaceTabID`, `PaneContentID`, `PaneSlotID`, `PanelModeID`, and `PaneKind`.
- Verification commands all include `-enableCodeCoverage NO`.
