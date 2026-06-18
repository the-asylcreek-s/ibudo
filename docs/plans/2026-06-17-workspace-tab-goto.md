# Workspace Tab Goto Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace `workspace_tab.first` and `workspace_tab.last` with payload-backed `workspace_tab.goto` and default `cmd-1` through `cmd-0` tab navigation.

**Architecture:** Keep keyboard routing unchanged: keymaps already produce `ActionRequest` values with payloads. Add one required-payload action descriptor, one runtime resolver for indexed workspace tabs, and payload-aware View menu items so numbered menu rows can be enabled only when their exact target exists.

**Tech Stack:** Swift 6, SwiftUI commands, XCTest, XcodeGen, IbudoCommands, IbudoStorage, Ibudo pane runtime.

---

## File Structure

- Modify `IbudoCommands/PaneActionHandlers.swift`
  - Replace `tabFirst` and `tabLast` handler slots with `tabGotoAvailability` and `tabGoto`.
- Modify `IbudoCommands/BuiltInActions.swift`
  - Register `workspace_tab.goto` with required numeric `index` payload.
  - Remove `workspace_tab.first` and `workspace_tab.last`.
- Modify `IbudoStorage/Configuration/IbudoKeymap.swift`
  - Add default `cmd-1` through `cmd-0` bindings in `Workspace`.
- Modify `IbudoCommands/ShortcutResolution.swift`
  - Add exact `ActionRequest` shortcut lookup for same-action different-payload menu shortcuts.
- Create `Ibudo/WorkspaceTabGotoTarget.swift`
  - Resolve `workspace_tab.goto` payloads to exact workspace tab records and availability reasons.
- Modify `Ibudo/PaneActionRuntimeHandlers.swift`
  - Wire `workspace_tab.goto` availability and dispatch.
- Modify `Ibudo/PaneActionRuntimeDispatch.swift`
  - Add indexed workspace-tab selection dispatch.
- Modify `Ibudo/WorkspaceTabNativeWindowCoordinator.swift`
  - Refresh native selection after `workspace_tab.goto`; remove first/last references.
- Modify `IbudoAppShell/AppChrome/AppShellView.swift`
  - Add payload-bearing menu items for `Go to Tab 1` through `Go to Tab 9` and `Go to Last Tab`.
- Modify `Ibudo/IbudoApp.swift`
  - Dispatch and check availability with `ActionRequest`, not only `ActionID`, for View menu rows.
- Modify tests under `IbudoTests`
  - Update action catalog, keymap, runtime, menu, and native sync expectations.

Do not commit during execution unless the user explicitly requests a commit.

---

### Task 1: Replace First/Last Action API With Goto

**Files:**

- Modify: `IbudoCommands/PaneActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoTests/Commands/PaneActionTests.swift`
- Modify: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`

- [ ] **Step 1: Write the failing action catalog test**

In `IbudoTests/Commands/PaneActionTests.swift`, replace the workspace-tab tail of `testPaneOperationActionsAreRegistered` with:

```swift
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.goto",
```

Add this assertion after the loop in the same test:

```swift
    XCTAssertNil(registry.descriptor(for: "workspace_tab.first"))
    XCTAssertNil(registry.descriptor(for: "workspace_tab.last"))
```

Add this test to `PaneActionTests`:

```swift
  func testWorkspaceTabGotoRequiresNumericIndexPayload() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try XCTUnwrap(registry.descriptor(for: "workspace_tab.goto"))

    XCTAssertEqual(descriptor.title, "Go to Workspace Tab")
    XCTAssertEqual(descriptor.category, .workspaceTab)
    XCTAssertEqual(descriptor.context, .workspaceTab)
    XCTAssertEqual(descriptor.payloadSchema.fields.keys.sorted(), ["index"])
    XCTAssertEqual(descriptor.payloadSchema.fields["index"]?.valueType, .number)
    XCTAssertEqual(descriptor.payloadSchema.fields["index"]?.isRequired, true)
    XCTAssertEqual(descriptor.sideEffects.contains(.mutatesSession), true)
  }
```

Update the local `paneActionHandlers` helper signature by replacing:

```swift
  tabFirst: @escaping ActionHandler = testPaneUnavailableHandler,
  tabLast: @escaping ActionHandler = testPaneUnavailableHandler
```

with:

```swift
  tabGoto: @escaping ActionHandler = testPaneUnavailableHandler
```

Update the helper body by replacing:

```swift
    tabFirstAvailability: { _, _ in .available },
    tabFirst: tabFirst,
    tabLastAvailability: { _, _ in .available },
    tabLast: tabLast
```

with:

```swift
    tabGotoAvailability: { _, _ in .available },
    tabGoto: tabGoto
```

In `IbudoTests/Commands/ActionRootSearchSourceTests.swift`, update the `availablePaneHandlers()` helper by replacing:

```swift
    tabFirstAvailability: { _, _ in .available },
    tabFirst: actionRootSearchPaneUnavailableHandler,
    tabLastAvailability: { _, _ in .available },
    tabLast: actionRootSearchPaneUnavailableHandler
```

with:

```swift
    tabGotoAvailability: { _, _ in .available },
    tabGoto: actionRootSearchPaneUnavailableHandler
```

- [ ] **Step 2: Run the failing unit tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/PaneActionTests/testPaneOperationActionsAreRegistered -only-testing:IbudoUnitTests/PaneActionTests/testWorkspaceTabGotoRequiresNumericIndexPayload
```

Expected: compile failure for missing `tabGotoAvailability` / `tabGoto`, or test failure because `workspace_tab.goto` is not registered.

- [ ] **Step 3: Update `PaneActionHandlers`**

In `IbudoCommands/PaneActionHandlers.swift`, replace the four stored properties:

```swift
  public let tabFirstAvailability: ActionAvailabilityEvaluator
  public let tabFirst: ActionHandler
  public let tabLastAvailability: ActionAvailabilityEvaluator
  public let tabLast: ActionHandler
```

with:

```swift
  public let tabGotoAvailability: ActionAvailabilityEvaluator
  public let tabGoto: ActionHandler
```

Replace the initializer parameters:

```swift
    tabFirstAvailability: @escaping ActionAvailabilityEvaluator,
    tabFirst: @escaping ActionHandler,
    tabLastAvailability: @escaping ActionAvailabilityEvaluator,
    tabLast: @escaping ActionHandler
```

with:

```swift
    tabGotoAvailability: @escaping ActionAvailabilityEvaluator,
    tabGoto: @escaping ActionHandler
```

Replace the stored assignments:

```swift
    self.tabFirstAvailability = tabFirstAvailability
    self.tabFirst = tabFirst
    self.tabLastAvailability = tabLastAvailability
    self.tabLast = tabLast
```

with:

```swift
    self.tabGotoAvailability = tabGotoAvailability
    self.tabGoto = tabGoto
```

In `public init(handler:)`, replace:

```swift
      tabFirstAvailability: { _, _ in .available },
      tabFirst: handler,
      tabLastAvailability: { _, _ in .available },
      tabLast: handler)
```

with:

```swift
      tabGotoAvailability: { _, _ in .available },
      tabGoto: handler)
```

In `public static let unavailable`, replace:

```swift
    tabFirstAvailability: paneOperationUnavailableEvaluator,
    tabFirst: paneOperationUnavailableHandler,
    tabLastAvailability: paneOperationUnavailableEvaluator,
    tabLast: paneOperationUnavailableHandler)
```

with:

```swift
    tabGotoAvailability: paneOperationUnavailableEvaluator,
    tabGoto: paneOperationUnavailableHandler)
```

- [ ] **Step 4: Update built-in action descriptors**

In `IbudoCommands/BuiltInActions.swift`, add this schema near the pane payload schemas:

```swift
  private static let workspaceTabGotoPayloadSchema = ActionPayloadSchema(fields: [
    "index": ActionPayloadField(.number)
  ])
```

In `workspaceTabNavigationDescriptors(actions:)`, replace the `workspace_tab.first` and `workspace_tab.last` descriptors with:

```swift
      descriptor(
        id: "workspace_tab.goto",
        title: "Go to Workspace Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabGotoPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.tabGotoAvailability,
        handler: actions.tabGoto
      ),
```

- [ ] **Step 5: Run the unit tests**

Run the same command from Step 2.

Expected: PASS.

---

### Task 2: Add Default Numbered Keymap Bindings And Payload-Specific Shortcut Lookup

**Files:**

- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Modify: `IbudoCommands/ShortcutResolution.swift`
- Modify: `IbudoTests/Commands/EffectiveShortcutMapTests.swift`

- [ ] **Step 1: Write failing shortcut tests**

Add this test to `IbudoTests/Commands/EffectiveShortcutMapTests.swift`:

```swift
  func testDefaultKeymapResolvesWorkspaceTabGotoShortcuts() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    XCTAssertEqual(result.diagnostics, [])
    XCTAssertEqual(result.conflictDiagnostics, [])

    let expectedIndexes: [(String, Double)] = [
      ("cmd-1", 1),
      ("cmd-2", 2),
      ("cmd-3", 3),
      ("cmd-4", 4),
      ("cmd-5", 5),
      ("cmd-6", 6),
      ("cmd-7", 7),
      ("cmd-8", 8),
      ("cmd-9", 9),
      ("cmd-0", 0),
    ]

    for expected in expectedIndexes {
      let shortcut = Shortcut(expected.0)
      XCTAssertEqual(
        result.map.binding(for: shortcut, in: .workspace),
        ResolvedShortcut(
          context: .workspace,
          shortcut: shortcut,
          actionID: "workspace_tab.goto",
          payload: ["index": .number(expected.1)]
        ),
        expected.0
      )
    }
  }
```

Add this test to `EffectiveShortcutMapTests`:

```swift
  func testActionRequestShortcutLookupMatchesPayload() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-1"),
          value: .action("workspace_tab.goto", payload: ["index": .number(1)])
        ),
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-0"),
          value: .action("workspace_tab.goto", payload: ["index": .number(0)])
        ),
      ]),
      registry: try ActionRegistry.builtIns()
    )

    XCTAssertEqual(
      result.map.primaryShortcut(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
      )?.shortcut,
      Shortcut("cmd-1")
    )
    XCTAssertEqual(
      result.map.primaryShortcut(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)])
      )?.shortcut,
      Shortcut("cmd-0")
    )
    XCTAssertNil(
      result.map.primaryShortcut(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
      )
    )
  }
```

- [ ] **Step 2: Run the failing unit tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/EffectiveShortcutMapTests/testDefaultKeymapResolvesWorkspaceTabGotoShortcuts -only-testing:IbudoUnitTests/EffectiveShortcutMapTests/testActionRequestShortcutLookupMatchesPayload
```

Expected: compile failure for missing `primaryShortcut(for: ActionRequest)` and failing default keymap assertions.

- [ ] **Step 3: Add payload-specific shortcut lookup**

In `IbudoCommands/ShortcutResolution.swift`, add these methods after `shortcuts(for actionID:)`:

```swift
  public func shortcuts(for request: ActionRequest) -> [ResolvedShortcut] {
    allBindings().filter { binding in
      binding.actionID == request.id && binding.payload == request.payload
    }
  }
```

Add this method after the existing `primaryShortcut(for actionID:)`:

```swift
  public func primaryShortcut(for request: ActionRequest) -> ResolvedShortcut? {
    shortcuts(for: request).first
  }
```

- [ ] **Step 4: Add default keymap bindings**

In `IbudoStorage/Configuration/IbudoKeymap.swift`, insert these bindings in the `Workspace` group:

```swift
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-1"),
      value: .action("workspace_tab.goto", payload: ["index": .number(1)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-2"),
      value: .action("workspace_tab.goto", payload: ["index": .number(2)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-3"),
      value: .action("workspace_tab.goto", payload: ["index": .number(3)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-4"),
      value: .action("workspace_tab.goto", payload: ["index": .number(4)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-5"),
      value: .action("workspace_tab.goto", payload: ["index": .number(5)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-6"),
      value: .action("workspace_tab.goto", payload: ["index": .number(6)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-7"),
      value: .action("workspace_tab.goto", payload: ["index": .number(7)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-8"),
      value: .action("workspace_tab.goto", payload: ["index": .number(8)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-9"),
      value: .action("workspace_tab.goto", payload: ["index": .number(9)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-0"),
      value: .action("workspace_tab.goto", payload: ["index": .number(0)])),
```

- [ ] **Step 5: Run the unit tests**

Run the same command from Step 2.

Expected: PASS.

---

### Task 3: Implement Runtime Indexed Tab Resolution

**Files:**

- Create: `Ibudo/WorkspaceTabGotoTarget.swift`
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`

- [ ] **Step 1: Write failing runtime tests**

Add these tests to `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`:

```swift
  func testWorkspaceTabGotoSelectsExactExistingIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
    let availability = runtime.actionDispatcher.availability(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let result = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(availability, .available)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }
```

```swift
  func testWorkspaceTabGotoZeroSelectsLastTab() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-1")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")
  }
```

```swift
  func testWorkspaceTabGotoRejectsMissingPositiveIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is not available.",
          diagnosticCode: "workspace_tab_index_not_found"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is not available.",
          diagnosticCode: "workspace_tab_index_not_found"
        ))
    )
  }
```

```swift
  func testWorkspaceTabGotoRejectsIndexAboveNine() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(10)])
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    )
  }
```

```swift
  func testWorkspaceTabGotoRejectsNonFiniteIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(.infinity)])
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    )
  }
```

```swift
  func testWorkspaceTabGotoEmitsNavigationSpanWithRequestedIndex() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.operation.navigate"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "workspace_tab.goto")
    XCTAssertEqual(attributes["workspace_tab.navigation"] as? String, "goto")
    XCTAssertEqual(attributes["workspace_tab.index"] as? Double, 0)
    XCTAssertEqual(attributes["workspace_tab.resolved_id"] as? String, "tab-2")
  }
```

- [ ] **Step 2: Run the failing component tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests/testWorkspaceTabGotoSelectsExactExistingIndex -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests/testWorkspaceTabGotoZeroSelectsLastTab -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests/testWorkspaceTabGotoRejectsMissingPositiveIndex -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests/testWorkspaceTabGotoRejectsIndexAboveNine -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests/testWorkspaceTabGotoRejectsNonFiniteIndex -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests/testWorkspaceTabGotoEmitsNavigationSpanWithRequestedIndex
```

Expected: compile failure for missing runtime handler and resolver.

- [ ] **Step 3: Add indexed target resolver**

Create `Ibudo/WorkspaceTabGotoTarget.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

enum WorkspaceTabGotoTarget {
  static func resolve(
    request: ActionRequest,
    tabs: [WorkspaceTabRecord]
  ) -> Result<WorkspaceTabRecord, ActionUnavailable> {
    guard let index = validIndex(in: request) else {
      return .failure(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    }

    guard !tabs.isEmpty else {
      return .failure(
        ActionUnavailable(
          reason: "No workspace tab is available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }

    if index == 0 {
      return .success(tabs[tabs.count - 1])
    }

    guard let tab = tabs.first(where: { $0.displayIndex == index }) else {
      return .failure(
        ActionUnavailable(
          reason: "Workspace tab index is not available.",
          diagnosticCode: "workspace_tab_index_not_found"
        ))
    }

    return .success(tab)
  }

  private static func validIndex(in request: ActionRequest) -> Int? {
    guard case .number(let value)? = request.payload["index"] else {
      return nil
    }
    guard value.isFinite,
      value.rounded(.towardZero) == value,
      (0.0...9.0).contains(value)
    else {
      return nil
    }
    return Int(value)
  }
}
```

- [ ] **Step 4: Wire availability and handler**

In `Ibudo/PaneActionRuntimeHandlers.swift`, replace:

```swift
      tabFirstAvailability: tabEdgeAvailability(runtime),
      tabFirst: tabFirstHandler(runtime),
      tabLastAvailability: tabEdgeAvailability(runtime),
      tabLast: tabLastHandler(runtime)
```

with:

```swift
      tabGotoAvailability: tabGotoAvailability(runtime),
      tabGoto: tabGotoHandler(runtime)
```

Replace `tabEdgeAvailability(_:)` with:

```swift
  private static func tabGotoAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        switch WorkspaceTabGotoTarget.resolve(request: request, tabs: runtime.store.tabs) {
        case .success:
          return .available
        case .failure(let unavailable):
          return .unavailable(unavailable)
        }
      }
    }
  }
```

Replace `tabFirstHandler(_:)` and `tabLastHandler(_:)` with:

```swift
  private static func tabGotoHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedWorkspaceTabHandler(
      runtime,
      navigation: "goto",
      additionalAttributes: { request, runtime in
        var attributes: [String: RuntimeTraceAttributeValue] = [:]
        if case .number(let requestedIndex)? = request.payload["index"] {
          attributes["workspace_tab.index"] = .number(requestedIndex)
        }
        switch WorkspaceTabGotoTarget.resolve(request: request, tabs: runtime.store.tabs) {
        case .success(let tab):
          attributes["workspace_tab.resolved_id"] = .string(tab.id.rawValue)
          return attributes
        case .failure:
          return attributes
        }
      }
    ) { request, _, runtime in
      selectIndexedTab(
        store: runtime.store,
        request: request,
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry
      )
    }
  }
```

Change `tracedWorkspaceTabHandler` to accept the request and attributes:

```swift
  private static func tracedWorkspaceTabHandler(
    _ runtime: PaneActionRuntimeContext,
    navigation: String,
    additionalAttributes:
      @escaping @MainActor (
        ActionRequest, PaneActionRuntimeContext
      ) -> [String: RuntimeTraceAttributeValue] = { _, _ in [:] },
    operation:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, PaneActionRuntimeContext
      ) -> ActionDispatchResult
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return paneOffMainThreadFailure(actionID: request.id)
      }
      return MainActor.assumeIsolated {
        var attributes = ["workspace_tab.navigation": RuntimeTraceAttributeValue.string(navigation)]
        attributes.merge(
          additionalAttributes(request, runtime),
          uniquingKeysWith: { _, new in new }
        )
        return traceWorkspaceTabOperation(
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          spanName: "workspace_tab.operation.navigate",
          actionID: request.id,
          context: context,
          additionalAttributes: attributes
        ) {
          operation(request, context, runtime)
        }
      }
    }
  }
```

Update `tabNavigationHandler` to match the new closure shape:

```swift
  private static func tabNavigationHandler(
    _ runtime: PaneActionRuntimeContext,
    offset: Int,
    navigation: String
  ) -> ActionHandler {
    tracedWorkspaceTabHandler(runtime, navigation: navigation) { _, context, runtime in
      selectAdjacentTab(
        store: runtime.store,
        context: context,
        offset: offset,
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry
      )
    }
  }
```

- [ ] **Step 5: Add indexed dispatch**

In `Ibudo/PaneActionRuntimeDispatch.swift`, add this function near `selectAdjacentTab`:

```swift
  static func selectIndexedTab(
    store: WorkspaceTabStore,
    request: ActionRequest,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?
  ) -> ActionDispatchResult {
    switch WorkspaceTabGotoTarget.resolve(request: request, tabs: store.tabs) {
    case .success(let targetTab):
      _ = store.selectTab(targetTab.id)
      focusCurrentRuntimeTerminalIfNeeded(
        tabID: targetTab.id,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
      return succeeded("workspace_tab.goto")
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
  }
```

- [ ] **Step 6: Run the component tests**

Run the same command from Step 2.

Expected: PASS.

---

### Task 4: Make View Menu Rows Payload-Aware

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`

- [ ] **Step 1: Write failing View menu tests**

In `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`, add:

```swift
import IbudoPaneRuntime
```

In `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`, update `testViewMenuPaneCommandsAreOrdered` to assert item IDs:

```swift
    XCTAssertEqual(
      menu.map(\.id),
      [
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
        "workspace_tab.goto.1",
        "workspace_tab.goto.2",
        "workspace_tab.goto.3",
        "workspace_tab.goto.4",
        "workspace_tab.goto.5",
        "workspace_tab.goto.6",
        "workspace_tab.goto.7",
        "workspace_tab.goto.8",
        "workspace_tab.goto.9",
        "workspace_tab.goto.last",
      ]
    )
```

Update `testViewMenuPaneCommandsAreGrouped` so the section list remains unchanged:

```swift
      [
        "Focus Pane",
        "Move Pane",
        "Split Pane",
        "Maximize Pane",
        "Rename Pane",
        "Close Pane",
        "Workspace Tab",
      ]
```

Add this test:

```swift
  func testViewMenuWorkspaceTabGotoItemsCarryPayloads() {
    let items = AppShellViewMenuDescriptor.sections
      .first { $0.title == "Workspace Tab" }?
      .items ?? []

    XCTAssertEqual(items.count, 10)
    XCTAssertEqual(
      items[0].request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
    )
    XCTAssertEqual(
      items[8].request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(9)])
    )
    XCTAssertEqual(
      items[9].request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)])
    )
  }
```

Add this test:

```swift
  func testNativeMenuShortcutDescriptorUsesActionRequestPayload() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(3)]),
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("3"), modifiers: .command)
    )
    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("0"), modifiers: .command)
    )
  }
```

Add this test:

```swift
  func testViewMenuWorkspaceTabGotoMissingPositiveIndexIsUnavailable() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = try ActionRegistry.builtIns(
      paneActions: .storeBacked(store: store, surfaceForTab: { _ in nil })
    )
    let dispatcher = ActionDispatcher(registry: registry)
    let context = store.actionContext(focusedWindowID: "window-1")
    let item = AppShellViewMenuDescriptor.Item(
      id: "workspace_tab.goto.2",
      title: "Go to Tab 2",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(2)]
    )

    let request = IbudoApp.viewMenuActionRequest(for: item, context: context)

    XCTAssertEqual(request.id, "workspace_tab.goto")
    XCTAssertEqual(request.payload, ["index": .number(2)])
    XCTAssertFalse(dispatcher.canDispatch(request, context: context))
    XCTAssertEqual(
      dispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is not available.",
          diagnosticCode: "workspace_tab_index_not_found"
        ))
    )
  }
```

Add this test:

```swift
  func testViewMenuWorkspaceTabGotoRequestPreservesPayload() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )
    let item = AppShellViewMenuDescriptor.Item(
      id: "workspace_tab.goto.3",
      title: "Go to Tab 3",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(3)]
    )

    let request = IbudoApp.viewMenuActionRequest(for: item, context: context)

    XCTAssertEqual(request.id, "workspace_tab.goto")
    XCTAssertEqual(request.payload, ["index": .number(3)])
  }
```

- [ ] **Step 2: Run failing menu tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoIntegrationTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testViewMenuPaneCommandsAreOrdered -only-testing:IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testViewMenuWorkspaceTabGotoItemsCarryPayloads -only-testing:IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorUsesActionRequestPayload -only-testing:IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testViewMenuWorkspaceTabGotoMissingPositiveIndexIsUnavailable -only-testing:IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testViewMenuWorkspaceTabGotoRequestPreservesPayload
```

Expected: compile failure because menu items are action-ID-only.

- [ ] **Step 3: Update the menu descriptor model**

In `IbudoAppShell/AppChrome/AppShellView.swift`, replace `AppShellViewMenuDescriptor.Item` with:

```swift
  public struct Item: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let actionID: ActionID
    public let payload: [String: ActionPayload]

    public var request: ActionRequest {
      ActionRequest(id: actionID, payload: payload)
    }

    public init(
      id: String? = nil,
      title: String,
      actionID: ActionID,
      payload: [String: ActionPayload] = [:]
    ) {
      self.id = id ?? actionID.rawValue
      self.title = title
      self.actionID = actionID
      self.payload = payload
    }
  }
```

Change `Section` to remove `Hashable`:

```swift
  public struct Section: Equatable, Sendable {
    public let title: String
    public let items: [Item]
  }
```

Replace the `Workspace Tab` section items with:

```swift
      items: numberedWorkspaceTabItems + [
        Item(
          id: "workspace_tab.goto.last",
          title: "Go to Last Tab",
          actionID: "workspace_tab.goto",
          payload: ["index": .number(0)]
        )
      ]),
```

Add this static property inside `AppShellViewMenuDescriptor`:

```swift
  private static let numberedWorkspaceTabItems = (1...9).map { index in
    Item(
      id: "workspace_tab.goto.\(index)",
      title: "Go to Tab \(index)",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(Double(index))]
    )
  }
```

- [ ] **Step 4: Dispatch menu items as requests**

In `Ibudo/IbudoApp.swift`, change the View menu loop from:

```swift
      ForEach(section.items, id: \.actionID) { item in
```

to:

```swift
      ForEach(section.items) { item in
```

In `viewMenuCommandButton`, replace action-ID-only shortcut lookup and dispatch with request-based lookup:

```swift
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: item.request,
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let button = Button(
      viewMenuTitle(for: item),
      action: {
        dispatchViewMenuAction(item)
      })
```

Replace the disabled check with:

```swift
      !isViewMenuActionAvailable(
        item,
        availabilityRevision: availabilityRevision
      )
```

Add an overload beside `nativeMenuShortcutDescriptor(for actionID:)`:

```swift
  static func nativeMenuShortcutDescriptor(
    for request: ActionRequest,
    shortcutMap: EffectiveShortcutMap?
  ) -> NativeMenuShortcutDescriptor? {
    guard let shortcut = shortcutMap?.primaryShortcut(for: request)?.shortcut else {
      return nil
    }
    return nativeMenuShortcutDescriptor(for: shortcut)
  }
```

Change `viewMenuTitle(for:)` to:

```swift
  fileprivate func viewMenuTitle(for item: AppShellViewMenuDescriptor.Item) -> String {
    let shortcutMap = runtime?.commandRoutingRuntime.shortcutMap
    return Self.menuTitle(item.title, for: item.request, shortcutMap: shortcutMap)
  }
```

Add request-based menu helpers while keeping existing action-ID helpers for existing tests and call sites:

```swift
  static func menuShortcutSuffix(
    for request: ActionRequest,
    shortcutMap: EffectiveShortcutMap?
  ) -> String? {
    guard let shortcutMap else {
      return nil
    }
    guard let shortcut = shortcutMap.primaryShortcut(for: request)?.shortcut else {
      return nil
    }
    return displayLabel(for: shortcut)
  }

  static func menuTitle(
    _ title: String,
    for request: ActionRequest,
    shortcutMap: EffectiveShortcutMap?
  ) -> String {
    title
  }
```

Replace `isViewMenuActionAvailable(_ actionID:)` with:

```swift
  fileprivate func isViewMenuActionAvailable(
    _ item: AppShellViewMenuDescriptor.Item,
    availabilityRevision: Int
  ) -> Bool {
    _ = availabilityRevision
    guard let runtime else {
      return false
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request = Self.viewMenuActionRequest(for: item, context: context)
    return runtime.actionDispatcher.canDispatch(request, context: context)
  }
```

Replace `dispatchViewMenuAction(_ actionID:)` with:

```swift
  fileprivate func dispatchViewMenuAction(_ item: AppShellViewMenuDescriptor.Item) {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }
    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request: ActionRequest
    if item.actionID == "pane.rename" {
      guard let renameRequest = paneRenameRequest(context: context) else {
        return
      }
      request = renameRequest
    } else {
      request = Self.viewMenuActionRequest(for: item, context: context)
    }
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
    )
    runtime.postDispatchObserver?(request, result)
  }
```

Add this static overload beside `viewMenuActionRequest(for actionID:)`:

```swift
  static func viewMenuActionRequest(
    for item: AppShellViewMenuDescriptor.Item,
    context: ActionContextSnapshot
  ) -> ActionRequest {
    guard item.payload.isEmpty else {
      return item.request
    }
    return viewMenuActionRequest(for: item.actionID, context: context)
  }
```

Keep `newTabMenuButton` using the existing action-ID dispatch path.

- [ ] **Step 5: Run menu tests**

Run the same command from Step 2.

Expected: PASS.

---

### Task 5: Clean Up First/Last References And Native Sync

**Files:**

- Modify: `Ibudo/WorkspaceTabNativeWindowCoordinator.swift`
- Modify: `IbudoTests/WorkspaceTabWindowActionBridgeTests.swift`
- Modify: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
- Modify: `docs/specs/2026-06-17-workspace-tab-goto-design.md`

- [ ] **Step 1: Write failing cleanup tests**

In `IbudoTests/WorkspaceTabWindowActionBridgeTests.swift`, replace any `workspace_tab.last` sync test request with:

```swift
      after: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")),
```

In `IbudoTests/Commands/ActionRootSearchSourceTests.swift`, rename `testWorkspaceTabCreateIsTheOnlyWorkspaceTabActionWithoutPayload` to:

```swift
  func testWorkspaceTabCreateIsTheOnlyVisibleWorkspaceTabActionWithUnavailablePaneRuntime() throws {
```

Keep its assertion:

```swift
    XCTAssertEqual(workspaceTabRows.map(\.id), ["action:workspace_tab.create"])
```

Add this assertion before the existing row assertions:

```swift
    XCTAssertNotNil(registry.descriptor(for: "workspace_tab.goto"))
    XCTAssertNil(registry.descriptor(for: "workspace_tab.first"))
    XCTAssertNil(registry.descriptor(for: "workspace_tab.last"))
```

- [ ] **Step 2: Run focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/ActionRootSearchSourceTests/testWorkspaceTabCreateIsTheOnlyVisibleWorkspaceTabActionWithUnavailablePaneRuntime
```

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoIntegrationTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoIntegrationTests/WorkspaceTabWindowActionBridgeTests
```

Expected: failure until production references are removed.

- [ ] **Step 3: Update native tab sync**

In `Ibudo/WorkspaceTabNativeWindowCoordinator.swift`, replace:

```swift
    case "workspace_tab.select",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.first",
      "workspace_tab.last":
```

with:

```swift
    case "workspace_tab.select",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.goto":
```

- [ ] **Step 4: Remove stale first/last references**

Run:

```bash
rg -n "workspace_tab\\.(first|last)|tabFirst|tabLast|First Tab" Ibudo IbudoCommands IbudoStorage IbudoAppShell IbudoTests docs
```

Expected after cleanup: matches only in historical docs under `docs/plans` or quoted migration context in the new spec. There should be no matches in live source or active tests. `Go to Last Tab` is intentional and must not be treated as stale.

Update `docs/specs/2026-06-17-workspace-tab-goto-design.md` status from:

```markdown
Status: draft.
```

to:

```markdown
Status: approved.
```

- [ ] **Step 5: Run cleanup tests**

Run the commands from Step 2 again.

Expected: PASS.

---

### Task 6: Final Verification

**Files:**

- Verify all modified source and test files.

- [ ] **Step 1: Regenerate project**

Run:

```bash
just generate
```

Expected: `xcodegen generate --spec project.yml` succeeds.

- [ ] **Step 2: Format Swift**

Run:

```bash
swift-format format --recursive --in-place Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoStorage IbudoTests
```

Expected: command exits 0.

- [ ] **Step 3: Run focused unit tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/PaneActionTests -only-testing:IbudoUnitTests/EffectiveShortcutMapTests -only-testing:IbudoUnitTests/ActionRootSearchSourceTests
```

Expected: TEST SUCCEEDED.

- [ ] **Step 4: Run focused component tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

Expected: TEST SUCCEEDED.

- [ ] **Step 5: Run focused integration tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoIntegrationTests -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-workspace-tab-goto" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoIntegrationTests/WorkspaceTabWindowActionBridgeTests -only-testing:IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
```

Expected: TEST SUCCEEDED.

- [ ] **Step 6: Run source search**

Run:

```bash
rg -n "workspace_tab\\.(first|last)|tabFirst|tabLast|First Tab" Ibudo IbudoCommands IbudoStorage IbudoAppShell IbudoTests
```

Expected: no output.

- [ ] **Step 7: Check git status**

Run:

```bash
git status --short
```

Expected: only files related to this plan and implementation are changed.
