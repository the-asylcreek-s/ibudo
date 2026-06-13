# Shared Request-Aware Availability Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make native menus, shortcuts, command palette rows, and pane chrome use one request-aware availability source.

**Architecture:** Availability becomes a preflight over the same `ActionRequest` that would be dispatched. `ActionDescriptor` availability evaluators receive both the canonical request and the action context, and `ActionDispatcher.availability(_:context:)` becomes the shared source used by dispatch, menu rendering, and search rows.

**Tech Stack:** Swift 6, XCTest, SwiftUI Commands, IbudoCommands action registry, Ibudo pane runtime, Bonsplit surfaces.

---

## File Structure

- Modify `IbudoCommands/ActionDescriptor.swift`
  - Change `ActionAvailabilityEvaluator` to accept `ActionRequest` and `ActionContextSnapshot`.
- Modify `IbudoCommands/ActionDispatcher.swift`
  - Add request-aware `availability(_:context:)`.
  - Add `canDispatch(_:context:)`.
  - Make `dispatch(_:context:confirmation:)` call `availability(_:context:)`.
- Modify `IbudoCommands/BuiltInActions.swift`
  - Update descriptor availability closures to the new signature.
  - Keep non-targeted actions request-agnostic with `{ _, context in ... }` or `{ _, _ in .available }`.
- Modify `IbudoCommands/PaneActionHandlers.swift`
  - Update handler property types automatically through `ActionAvailabilityEvaluator`.
- Modify `Ibudo/RuntimeLaunchBootstrap.swift`
  - Make pane availability resolve `PaneActionTarget` from request plus context.
  - Stop pane availability from using `store.selectedTab` when request/context names a tab.
- Modify `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
  - Inject a request-aware availability function.
  - Filter rows through the shared availability source.
- Modify `IbudoCommands/RootSearch/PaneRootSearchSource.swift`
  - Inject a request-aware availability function.
  - Compute `enabled` for pane row actions using concrete payloads.
- Modify `Ibudo/RuntimeLaunchBootstrap.swift`
  - Pass the dispatcher availability function into root search sources.
- Modify `Ibudo/IbudoApp.swift`
  - Replace direct descriptor availability checks with `ActionDispatcher.availability`.
  - Build the same concrete pane request that menu dispatch will use.
- Modify tests in:
  - `IbudoTests/Commands/ActionDispatcherTests.swift`
  - `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
  - `IbudoTests/Commands/RootSearchEngineTests.swift`
  - `IbudoTests/RuntimeLaunchBootstrapTests.swift`
  - `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

No commit steps are included. This repository says never commit unless explicitly requested.

---

### Task 1: Make Action Descriptor Availability Request-Aware

**Files:**

- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoTests/Commands/ActionDispatcherTests.swift`

- [ ] **Step 1: Write failing dispatcher tests for request-aware availability**

Add these tests to `IbudoTests/Commands/ActionDispatcherTests.swift` before `testUnavailableActionDoesNotExecuteHandler()`:

```swift
func testAvailabilityValidatesPayloadBeforeEvaluatingDescriptor() throws {
  let executed = ExecutionProbe()
  let descriptor = Self.descriptor(
    id: "pane.close",
    payloadSchema: ActionPayloadSchema(fields: [
      "pane_id": ActionPayloadField(.string)
    ]),
    availability: { _, _ in
      executed.markExecuted()
      return .available
    }
  )
  let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

  let availability = dispatcher.availability(
    ActionRequest(id: "pane.close", payload: ["pane_id": .number(1)]),
    context: ActionContextSnapshot()
  )

  XCTAssertFalse(executed.didExecute)
  XCTAssertEqual(
    availability,
    .unavailable(
      ActionUnavailable(
        reason: "Invalid payload for action: pane.close; expected string for payload key: pane_id",
        diagnosticCode: "invalid_payload"
      ))
  )
}

func testAvailabilityPassesCanonicalRequestToDescriptor() throws {
  let captured = RequestCapture()
  let descriptor = Self.descriptor(
    id: "pane.split_right",
    availability: { request, _ in
      captured.capture(request)
      return .available
    }
  )
  let dispatcher = ActionDispatcher(
    registry: try ActionRegistry(
      descriptors: [descriptor],
      deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
    ))

  let availability = dispatcher.availability(
    ActionRequest(id: "pane.split_vertical", payload: ["pane_id": .string("pane-1")]),
    context: ActionContextSnapshot()
  )

  XCTAssertEqual(availability, .available)
  XCTAssertEqual(captured.request?.id, "pane.split_right")
  XCTAssertEqual(captured.request?.payload["pane_id"], .string("pane-1"))
}

func testCanDispatchUsesRequestAwareAvailability() throws {
  let descriptor = Self.descriptor(
    id: "pane.close",
    availability: { request, _ in
      request.payload["pane_id"] == .string("pane-1")
        ? .available
        : .unavailable(ActionUnavailable(reason: "Wrong pane.", diagnosticCode: "wrong_pane"))
    }
  )
  let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

  XCTAssertTrue(
    dispatcher.canDispatch(
      ActionRequest(id: "pane.close", payload: ["pane_id": .string("pane-1")]),
      context: ActionContextSnapshot()
    )
  )
  XCTAssertFalse(
    dispatcher.canDispatch(
      ActionRequest(id: "pane.close", payload: ["pane_id": .string("pane-2")]),
      context: ActionContextSnapshot()
    )
  )
}
```

Add this helper after `ExecutionProbe`:

```swift
final class RequestCapture: @unchecked Sendable {
  private(set) var request: ActionRequest?

  func capture(_ request: ActionRequest) {
    self.request = request
  }
}
```

Update the test helper signature in the same file:

```swift
private static func descriptor(
  id: ActionID,
  payloadSchema: ActionPayloadSchema = .empty,
  sideEffects: ActionSideEffects = [],
  requiresConfirmation: Bool = false,
  confirmationPrompt: ActionConfirmationPrompt? = nil,
  availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
  handler: @escaping ActionHandler = { request, _ in
    .succeeded(ActionDispatchReceipt(actionID: request.id))
  }
) -> ActionDescriptor
```

- [ ] **Step 2: Run the focused test and confirm it fails**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-1 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionDispatcherTests
```

Expected: compilation fails because `ActionAvailabilityEvaluator` still takes only `ActionContextSnapshot`, and `ActionDispatcher.availability` / `canDispatch` do not exist.

- [ ] **Step 3: Change the evaluator type**

In `IbudoCommands/ActionDescriptor.swift`, replace:

```swift
public typealias ActionAvailabilityEvaluator =
  @Sendable (ActionContextSnapshot) -> ActionAvailability
```

with:

```swift
public typealias ActionAvailabilityEvaluator =
  @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability
```

- [ ] **Step 4: Add dispatcher availability API**

In `IbudoCommands/ActionDispatcher.swift`, add this method before `dispatch(_:context:confirmation:)`:

```swift
public func availability(
  _ request: ActionRequest,
  context: ActionContextSnapshot
) -> ActionAvailability {
  let descriptor: ActionDescriptor
  let canonicalRequest: ActionRequest
  switch registry.validate(request) {
  case .valid(let success):
    descriptor = success.descriptor
    canonicalRequest = ActionRequest(id: success.canonicalID, payload: request.payload)
  case .invalid(let failure):
    return .unavailable(Self.invalidPayloadUnavailable(failure))
  }

  return descriptor.availability(canonicalRequest, context)
}

public func canDispatch(
  _ request: ActionRequest,
  context: ActionContextSnapshot
) -> Bool {
  availability(request, context: context) == .available
}
```

In `dispatch(_:context:confirmation:)`, replace the existing availability switch:

```swift
switch descriptor.availability(context) {
case .available:
  break
case .unavailable(let unavailable), .hidden(let unavailable):
  availabilityRejectionObserver?(canonicalRequest, context, unavailable)
  return .unavailable(unavailable)
}
```

with:

```swift
switch descriptor.availability(canonicalRequest, context) {
case .available:
  break
case .unavailable(let unavailable), .hidden(let unavailable):
  availabilityRejectionObserver?(canonicalRequest, context, unavailable)
  return .unavailable(unavailable)
}
```

Add this helper near `invalidPayloadFailure(_:)`:

```swift
private static func invalidPayloadUnavailable(
  _ failure: ActionRequestValidationFailure
) -> ActionUnavailable {
  ActionUnavailable(
    reason: invalidPayloadMessage(failure),
    diagnosticCode: "invalid_payload"
  )
}
```

- [ ] **Step 5: Mechanically update non-request-aware closures**

In `IbudoCommands/BuiltInActions.swift`, change closures like:

```swift
availability: { _ in .available }
```

to:

```swift
availability: { _, _ in .available }
```

Change context-aware closures like:

```swift
private static let terminalClearAvailability: ActionAvailabilityEvaluator = { context in
```

to:

```swift
private static let terminalClearAvailability: ActionAvailabilityEvaluator = { _, context in
```

Apply the same pattern to `gitCommitAvailability`, `gitDiscardAvailability`, and any other `ActionAvailabilityEvaluator` constants.

- [ ] **Step 6: Update direct descriptor availability call sites enough to compile**

Temporarily change direct calls from:

```swift
descriptor.availability(context)
```

to:

```swift
descriptor.availability(ActionRequest(id: descriptor.id), context)
```

This temporary shape will be replaced by dispatcher-owned availability in later tasks.

- [ ] **Step 7: Run the focused dispatcher tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-1 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionDispatcherTests
```

Expected: `ActionDispatcherTests` passes.

---

### Task 2: Make Pane Availability Resolve the Same Target as Dispatch

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing tests for targeted pane availability**

Add these tests to `IbudoTests/RuntimeLaunchBootstrapTests.swift` after `testPaneMoveRightPreservesPaneContentIDs()`:

```swift
func testPaneToggleMaximizeAvailabilityUsesRequestTargetWhenStoreSelectionDiffers() throws {
  let database = try Self.migratedDatabase()
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: Self.testTraceRecorder(),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )
  let projection = WorkspaceTabActionContextProjection(
    workspaceTabStore: runtime.workspaceTabStore,
    bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
  )
  let tabOneSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
  _ = tabOneSurface.performSplitRight(targetPaneContentID: "pane-1")

  _ = runtime.actionDispatcher.dispatch(
    ActionRequest(id: "workspace_tab.create"),
    context: runtime.currentActionContext(focusedWindowID: "window-1")
  )
  XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")

  let request = ActionRequest(
    id: "pane.toggle_maximize",
    payload: [
      "workspace_tab_id": .string("tab-1"),
      "pane_id": .string("pane-1"),
    ]
  )
  let context = runtime.workspaceTabStore.actionContext(
    tabID: "tab-1",
    focusedWindowID: "window-1"
  )

  XCTAssertEqual(runtime.actionDispatcher.availability(request, context: context), .available)
}

func testPaneCloseAvailabilityUsesRequestTargetWhenStoreSelectionDiffers() throws {
  let database = try Self.migratedDatabase()
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: Self.testTraceRecorder(),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )
  let projection = WorkspaceTabActionContextProjection(
    workspaceTabStore: runtime.workspaceTabStore,
    bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
  )
  let tabOneSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
  _ = tabOneSurface.performSplitRight(targetPaneContentID: "pane-1")

  _ = runtime.actionDispatcher.dispatch(
    ActionRequest(id: "workspace_tab.create"),
    context: runtime.currentActionContext(focusedWindowID: "window-1")
  )

  let request = ActionRequest(
    id: "pane.close",
    payload: [
      "workspace_tab_id": .string("tab-1"),
      "pane_id": .string("pane-1"),
    ]
  )
  let context = runtime.workspaceTabStore.actionContext(
    tabID: "tab-1",
    focusedWindowID: "window-1"
  )

  XCTAssertEqual(runtime.actionDispatcher.availability(request, context: context), .available)
}
```

- [ ] **Step 2: Run the focused runtime tests and confirm failure**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-2 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneToggleMaximizeAvailabilityUsesRequestTargetWhenStoreSelectionDiffers -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneCloseAvailabilityUsesRequestTargetWhenStoreSelectionDiffers
```

Expected: tests fail because close/maximize availability uses `store.selectedTab`, which now points at `tab-2`.

- [ ] **Step 3: Update pane availability closure signatures**

In `Ibudo/RuntimeLaunchBootstrap.swift`, update pane closure signatures from:

```swift
splitRightAvailability: { _ in
  MainActor.assumeIsolated { focusedPaneAvailability(store: store) }
},
```

to:

```swift
splitRightAvailability: { request, context in
  MainActor.assumeIsolated {
    focusedPaneAvailability(request: request, context: context, store: store)
  }
},
```

Apply this request/context pattern to:

- `splitRightAvailability`
- `splitDownAvailability`
- `closeAvailability`
- `focusAvailability`
- `focusLeftAvailability`
- `focusRightAvailability`
- `focusUpAvailability`
- `focusDownAvailability`
- `moveLeftAvailability`
- `moveRightAvailability`
- `moveUpAvailability`
- `moveDownAvailability`
- `reorderInSlotAvailability`
- `moveToSlotAvailability`
- `splitWithPaneAvailability`
- `renameAvailability`
- `clearTitleAvailability`
- `toggleMaximizeAvailability`
- `tabNextAvailability`
- `tabPreviousAvailability`

Workspace-tab `first` and `last` can ignore request:

```swift
tabFirstAvailability: { _, _ in
  MainActor.assumeIsolated { ... }
}
```

- [ ] **Step 4: Replace pane availability helpers**

Replace `closeAvailability(store:)`, `focusedPaneAvailability(store:)`, and `maximizeAvailability(store:)` with request-aware versions:

```swift
private static func closeAvailability(
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore
) -> ActionAvailability {
  guard let tab = targetTab(request: request, context: context, store: store) else {
    return .unavailable(
      ActionUnavailable(reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    )
  }
  guard tab.paneContents.count > 1 else {
    return .unavailable(
      ActionUnavailable(reason: "Cannot close the last pane.", diagnosticCode: "last_pane_rejected")
    )
  }
  guard targetPaneID(request: request, context: context, store: store, tab: tab) != nil else {
    return .unavailable(
      ActionUnavailable(reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    )
  }
  return .available
}

private static func focusedPaneAvailability(
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore
) -> ActionAvailability {
  guard let tab = targetTab(request: request, context: context, store: store) else {
    return .unavailable(
      ActionUnavailable(reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    )
  }
  guard targetPaneID(request: request, context: context, store: store, tab: tab) != nil else {
    return .unavailable(
      ActionUnavailable(reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    )
  }
  return .available
}

private static func maximizeAvailability(
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore
) -> ActionAvailability {
  guard let tab = targetTab(request: request, context: context, store: store) else {
    return .unavailable(
      ActionUnavailable(reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    )
  }
  guard let focusedPaneContentID = targetPaneID(request: request, context: context, store: store, tab: tab) else {
    return .unavailable(
      ActionUnavailable(reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    )
  }
  guard tab.paneContents.count > 1 else {
    return .unavailable(
      ActionUnavailable(reason: "Pane maximize is not available.", diagnosticCode: "pane_maximize_unavailable")
    )
  }
  guard tab.paneContents.contains(where: { $0.id == focusedPaneContentID }) else {
    return .unavailable(
      ActionUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    )
  }
  return .available
}
```

Add target helpers near `PaneActionTarget` or with the other private helpers:

```swift
private static func targetTab(
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore
) -> WorkspaceTabRecord? {
  let tabID = payloadString("workspace_tab_id", in: request).map(WorkspaceTabID.init(rawValue:))
    ?? context.workspaceTab?.id
    ?? store.selectedTabID
  return store.tabs.first { $0.id == tabID }
}

private static func targetPaneID(
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore,
  tab: WorkspaceTabRecord
) -> PaneContentID? {
  let paneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    ?? context.focusedPane?.id
    ?? tab.focusState.focusedPaneContentID
  guard let paneID else { return nil }
  return tab.paneContents.contains(where: { $0.id == paneID }) ? paneID : nil
}
```

- [ ] **Step 5: Update adjacent pane availability**

Replace `adjacentPaneAvailability(direction:context:store:surfaceForTab:)` with:

```swift
private static func adjacentPaneAvailability(
  direction: NavigationDirection,
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore,
  surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
) -> ActionAvailability {
  if case .unavailable(let unavailable) = focusedPaneAvailability(
    request: request,
    context: context,
    store: store
  ) {
    return .unavailable(unavailable)
  }
  guard let tab = targetTab(request: request, context: context, store: store) else {
    return .unavailable(
      ActionUnavailable(reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    )
  }
  guard let paneID = targetPaneID(request: request, context: context, store: store, tab: tab) else {
    return .unavailable(
      ActionUnavailable(reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    )
  }
  guard let surface = surfaceForTab(tab.id) else {
    return .unavailable(
      ActionUnavailable(reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    )
  }
  guard surface.hasAdjacentPane(direction: direction, from: paneID) else {
    return .unavailable(
      ActionUnavailable(reason: "No adjacent pane is available.", diagnosticCode: "pane_adjacent_target_missing")
    )
  }
  return .available
}
```

Update all adjacent closure calls to pass `request`.

- [ ] **Step 6: Run focused runtime tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-2 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneToggleMaximizeAvailabilityUsesRequestTargetWhenStoreSelectionDiffers -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testPaneCloseAvailabilityUsesRequestTargetWhenStoreSelectionDiffers
```

Expected: both tests pass.

---

### Task 3: Move Native Menu Availability to the Shared Source

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Write tests for menu request construction**

Add tests to `IbudoTests/CommandRoutingLaunchBootstrapTests.swift` near existing View menu tests:

```swift
func testViewMenuPaneRequestIncludesFocusedPaneTarget() {
  let context = ActionContextSnapshot(
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
    focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
  )

  let request = IbudoApp.viewMenuActionRequest(for: "pane.close", context: context)

  XCTAssertEqual(request.id, "pane.close")
  XCTAssertEqual(request.payload["workspace_tab_id"], .string("tab-1"))
  XCTAssertEqual(request.payload["pane_id"], .string("pane-2"))
}

func testViewMenuWorkspaceTabRequestHasNoPanePayload() {
  let context = ActionContextSnapshot(
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
    focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
  )

  let request = IbudoApp.viewMenuActionRequest(for: "workspace_tab.next", context: context)

  XCTAssertEqual(request.id, "workspace_tab.next")
  XCTAssertTrue(request.payload.isEmpty)
}
```

- [ ] **Step 2: Run focused menu tests and confirm failure**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-3 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuPaneRequestIncludesFocusedPaneTarget -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuWorkspaceTabRequestHasNoPanePayload
```

Expected: compile failure because `IbudoApp.viewMenuActionRequest(for:context:)` does not exist.

- [ ] **Step 3: Add menu request builder**

In `Ibudo/IbudoApp.swift`, add this static helper in the `extension IbudoApp` block:

```swift
static func viewMenuActionRequest(
  for actionID: ActionID,
  context: ActionContextSnapshot
) -> ActionRequest {
  guard actionID.rawValue.hasPrefix("pane.") else {
    return ActionRequest(id: actionID)
  }

  var payload: [String: ActionPayload] = [:]
  if let tabID = context.workspaceTab?.id {
    payload["workspace_tab_id"] = .string(tabID.rawValue)
  }
  if let paneID = context.focusedPane?.id {
    payload["pane_id"] = .string(paneID.rawValue)
  }
  return ActionRequest(id: actionID, payload: payload)
}
```

- [ ] **Step 4: Route menu availability through dispatcher**

Replace `isViewMenuActionAvailable(_:)` with:

```swift
fileprivate func isViewMenuActionAvailable(_ actionID: ActionID) -> Bool {
  guard let runtime else {
    return false
  }
  let context = AppShellRouteContextProvider.currentActionContext()
  let request = Self.viewMenuActionRequest(for: actionID, context: context)
  return runtime.actionDispatcher.canDispatch(request, context: context)
}
```

In `dispatchViewMenuAction(_:)`, change request construction from:

```swift
let request: ActionRequest
if actionID == "pane.rename" {
  guard let renameRequest = paneRenameRequest(context: context) else {
    return
  }
  request = renameRequest
} else {
  request = ActionRequest(id: actionID)
}
```

to:

```swift
let request: ActionRequest
if actionID == "pane.rename" {
  guard let renameRequest = paneRenameRequest(context: context) else {
    return
  }
  request = renameRequest
} else {
  request = Self.viewMenuActionRequest(for: actionID, context: context)
}
```

- [ ] **Step 5: Run focused menu tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-3 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuPaneRequestIncludesFocusedPaneTarget -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuWorkspaceTabRequestHasNoPanePayload
```

Expected: tests pass.

---

### Task 4: Make Root Search and Composer Rows Use Dispatcher Availability

**Files:**

- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Modify: `IbudoCommands/RootSearch/PaneRootSearchSource.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
- Modify: `IbudoTests/Commands/RootSearchEngineTests.swift`

- [ ] **Step 1: Add source tests for request-aware availability**

In `IbudoTests/Commands/ActionRootSearchSourceTests.swift`, add:

```swift
func testActionRowsUseSharedAvailability() throws {
  let registry = try ActionRegistry(descriptors: [
    Self.descriptor(id: "pane.close")
  ])
  let source = ActionRootSearchSource(
    registry: registry,
    shortcutLabels: [:],
    availability: { request, _ in
      request.id == "pane.close"
        ? .unavailable(ActionUnavailable(reason: "No pane.", diagnosticCode: "missing_pane"))
        : .available
    }
  )

  let rows = source.rows(context: .empty)

  XCTAssertTrue(rows.isEmpty)
}
```

In `IbudoTests/Commands/RootSearchEngineTests.swift`, add:

```swift
func testPaneRowsUseSharedAvailabilityForSecondaryActions() {
  let source = PaneRootSearchSource(
    availability: { request, _ in
      request.id == "pane.close"
        ? .unavailable(ActionUnavailable(reason: "Cannot close.", diagnosticCode: "close_unavailable"))
        : .available
    }
  )

  let rows = source.rows(
    context: RootSearchContext(
      capturedActionContext: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
        focusedPane: PaneActionContext(id: "pane-1", index: 1, kind: .terminal, title: "Terminal 1")
      ),
      activeContexts: [.terminalPane],
      paletteOpen: true,
      panes: [
        PaneSearchContext(
          id: "pane-1",
          index: 1,
          kind: .terminal,
          title: "Terminal 1",
          workspaceTabID: "tab-1"
        )
      ]
    )
  )

  let close = rows.first?.secondaryActions.first { $0.actionID == "pane.close" }
  let splitRight = rows.first?.secondaryActions.first { $0.actionID == "pane.split_right" }
  XCTAssertEqual(close?.enabled, false)
  XCTAssertEqual(splitRight?.enabled, true)
}
```

- [ ] **Step 2: Run source tests and confirm failure**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-4 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRootSearchSourceTests/testActionRowsUseSharedAvailability -only-testing:IbudoTests/RootSearchEngineTests/testPaneRowsUseSharedAvailabilityForSecondaryActions
```

Expected: compile failure because the sources do not accept an availability function.

- [ ] **Step 3: Update `ActionRootSearchSource`**

Change `ActionRootSearchSource` to store an availability closure:

```swift
private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

public init(
  registry: ActionRegistry,
  shortcutLabels: [ActionID: String],
  availability: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = { _, _ in .available }
) {
  descriptors = registry.allDescriptors()
  self.shortcutLabels = shortcutLabels
  self.availability = availability
}
```

Replace:

```swift
guard descriptor.availability(context.capturedActionContext) == .available else {
  return nil
}
```

with:

```swift
let request = ActionRequest(id: descriptor.id)
guard availability(request, context.capturedActionContext) == .available else {
  return nil
}
```

- [ ] **Step 4: Update `PaneRootSearchSource`**

Change the type to accept availability:

```swift
public struct PaneRootSearchSource: Sendable {
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    availability: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = { _, _ in .available }
  ) {
    self.availability = availability
  }
```

Add a helper:

```swift
private func action(
  title: String,
  actionID: ActionID,
  payload: [String: ActionPayload],
  context: RootSearchContext
) -> RootSearchAction {
  let request = ActionRequest(id: actionID, payload: payload)
  return RootSearchAction(
    title: title,
    actionID: actionID,
    payload: payload,
    enabled: availability(request, context.capturedActionContext) == .available
  )
}
```

Use the helper for primary and secondary pane actions:

```swift
primaryAction: action(
  title: "Focus Pane",
  actionID: "pane.focus",
  payload: payload,
  context: context
),
secondaryActions: [
  action(title: "Close", actionID: "pane.close", payload: payload, context: context),
  action(title: "Split Right", actionID: "pane.split_right", payload: payload, context: context),
  action(title: "Split Down", actionID: "pane.split_down", payload: payload, context: context),
  action(title: "Toggle Maximize", actionID: "pane.toggle_maximize", payload: payload, context: context),
]
```

- [ ] **Step 5: Wire runtime search sources to dispatcher availability**

In `RuntimeLaunchBootstrap.commandPaletteController(...)`, replace:

```swift
let source = ActionRootSearchSource(
  registry: registry,
  shortcutLabels: shortcutLabels(from: traceDependencies.commandRoutingRuntime.shortcutMap)
)
let paneSource = PaneRootSearchSource()
```

with:

```swift
let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
  request, context in
  traceDependencies.commandRoutingRuntime.dispatcher.availability(request, context: context)
}
let source = ActionRootSearchSource(
  registry: registry,
  shortcutLabels: shortcutLabels(from: traceDependencies.commandRoutingRuntime.shortcutMap),
  availability: availability
)
let paneSource = PaneRootSearchSource(availability: availability)
```

- [ ] **Step 6: Run focused source tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-4 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRootSearchSourceTests/testActionRowsUseSharedAvailability -only-testing:IbudoTests/RootSearchEngineTests/testPaneRowsUseSharedAvailabilityForSecondaryActions
```

Expected: tests pass.

---

### Task 5: Replace Remaining Direct Descriptor Availability Calls

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Modify tests that call `descriptor.availability(...)`.

- [ ] **Step 1: Search for direct availability calls**

Run:

```bash
rg -n "\\.availability\\(" Ibudo IbudoCommands IbudoTests IbudoAppShell
```

Expected after Tasks 1-4: remaining direct calls are tests or descriptor construction only.

- [ ] **Step 2: Update tests to use request-aware availability**

For tests that intentionally inspect descriptors, change:

```swift
descriptor.availability(ActionContextSnapshot())
```

to:

```swift
descriptor.availability(ActionRequest(id: descriptor.id), ActionContextSnapshot())
```

For runtime/action integration tests, prefer dispatcher availability:

```swift
runtime.actionDispatcher.availability(
  ActionRequest(id: "pane.close"),
  context: runtime.currentActionContext(focusedWindowID: "window-1")
)
```

- [ ] **Step 3: Ensure app code has no direct descriptor availability checks**

Run:

```bash
rg -n "\\.availability\\(" Ibudo IbudoCommands IbudoAppShell
```

Expected: app/source code uses either `ActionDescriptor` construction or `ActionDispatcher.availability`; no UI code calls `descriptor.availability(...)` directly.

---

### Task 6: Verification

**Files:**

- No new files.

- [ ] **Step 1: Run action and runtime focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionDispatcherTests -only-testing:IbudoTests/ActionRootSearchSourceTests -only-testing:IbudoTests/RootSearchEngineTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: selected suites pass.

- [ ] **Step 2: Run full test suite if focused tests pass**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-request-aware-availability-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: full suite passes. If the macOS test runner stalls after `Testing started`, record that as unresolved infrastructure behavior and keep the focused compile/test evidence.

- [ ] **Step 3: Manual runtime check**

Launch the app through the existing local workflow. With multiple panes in the active workspace tab:

- View menu `Close Pane` is enabled when the focused tab has more than one pane.
- View menu `Toggle Maximize` is enabled when the focused tab has more than one pane.
- Directional focus/move items are enabled only when Bonsplit reports an adjacent pane for that direction.
- Command palette pane rows show the same enabled state as the View menu for the same pane target.

---

## Self-Review

- Spec coverage: The plan makes `ActionDescriptor` request-aware, creates `ActionDispatcher.availability(_:context:)`, routes native menu checks through the dispatcher, and updates command palette/pane rows to use the same source.
- Placeholder scan: No task contains TBD/TODO/fill-in language.
- Type consistency: The canonical shared API name is `availability(_:context:)`; `canDispatch(_:context:)` is a bool convenience only.
