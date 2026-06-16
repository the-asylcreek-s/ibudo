# Cmd-T Workspace Tab Creation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Pressing Cmd-T creates and selects a new app-managed workspace tab.

**Architecture:** Reuse the existing `workspace_tab.create` action and store-backed runtime handler. Add Cmd-T to the default keymap in the app-global workspace context, then expose the same action as a native File menu item by replacing SwiftUI's `.newItem` command group so the shortcut is visible and AppKit key equivalents route through the existing shortcut bridge.

**Tech Stack:** Swift, SwiftUI Commands, AppKit `NSEvent`, XCTest, existing Ibudo command routing.

---

## Files

- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
  - Adds the default `cmd-t` binding for `workspace_tab.create`.
- Modify: `Ibudo/IbudoApp.swift`
  - Replaces the empty `.newItem` command group with a New Tab menu item under the native File menu.
  - Dispatches menu selection through the existing action dispatch path.
- Modify: `IbudoTests/Commands/EffectiveShortcutMapTests.swift`
  - Verifies the default keymap resolves Cmd-T to `workspace_tab.create`.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`
  - Verifies native menu shortcut descriptor and request construction.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
  - Verifies shortcut dispatch routes Cmd-T to the action dispatcher.

Do not commit unless explicitly requested.
UI and integration validation are user-owned for this plan. Implementation agents should run only focused unit-level tests and leave final app/runtime acceptance to the user.

---

### Task 1: Add Default Cmd-T Shortcut

**Files:**

- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Test: `IbudoTests/Commands/EffectiveShortcutMapTests.swift`

- [ ] **Step 1: Write the failing default-keymap test**

Add this test to `EffectiveShortcutMapTests`:

```swift
func testDefaultKeymapResolvesNewWorkspaceTabShortcut() throws {
  let result = EffectiveShortcutMap.build(
    keymap: .defaults,
    registry: try ActionRegistry.builtIns()
  )

  XCTAssertEqual(result.diagnostics, [])
  XCTAssertEqual(result.conflictDiagnostics, [])
  XCTAssertEqual(
    result.map.binding(for: Shortcut("cmd-t"), in: .workspace),
    ResolvedShortcut(
      context: .workspace,
      shortcut: Shortcut("cmd-t"),
      actionID: "workspace_tab.create",
      payload: [:]
    )
  )
}
```

- [ ] **Step 2: Run the focused red test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-cmd-t-shortcut-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/EffectiveShortcutMapTests/testDefaultKeymapResolvesNewWorkspaceTabShortcut
```

Expected: fail because `cmd-t` is not bound in `.defaults`.

- [ ] **Step 3: Add the default binding**

In `IbudoStorage/Configuration/IbudoKeymap.swift`, insert this binding after the command palette binding:

```swift
KeymapBinding(
  context: .workspace, shortcut: Shortcut("cmd-t"),
  value: .action("workspace_tab.create", payload: [:])),
```

Keep the context as `.workspace`. `AppShellRouteContextProvider` always installs workspace context, and the shortcut context graph treats `.workspaceTab` as overlapping broadly; `.workspace` is the clean app-global scope for creating a tab.

- [ ] **Step 4: Run the focused green test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-cmd-t-shortcut-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/EffectiveShortcutMapTests/testDefaultKeymapResolvesNewWorkspaceTabShortcut
```

Expected: pass.

---

### Task 2: Add Native File Menu New Tab Item

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`

- [ ] **Step 1: Write native shortcut descriptor test**

Add this test to `CommandRoutingLaunchBootstrapTests+ViewMenu.swift`:

```swift
func testNativeMenuShortcutDescriptorForNewTabUsesCommandT() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )

  XCTAssertEqual(
    IbudoApp.nativeMenuShortcutDescriptor(
      for: "workspace_tab.create",
      shortcutMap: runtime.shortcutMap
    ),
    IbudoApp.NativeMenuShortcutDescriptor(key: .character("t"), modifiers: .command)
  )
}
```

- [ ] **Step 2: Write New Tab request construction test**

Add this test to `CommandRoutingLaunchBootstrapTests+ViewMenu.swift`:

```swift
func testNewTabMenuRequestHasNoPayload() {
  let context = ActionContextSnapshot(
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
    focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
  )

  let request = IbudoApp.viewMenuActionRequest(
    for: "workspace_tab.create",
    context: context
  )

  XCTAssertEqual(request.id, "workspace_tab.create")
  XCTAssertTrue(request.payload.isEmpty)
}
```

- [ ] **Step 3: Run the focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-cmd-t-menu-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorForNewTabUsesCommandT -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNewTabMenuRequestHasNoPayload
```

Expected: descriptor test passes only after Task 1; request test should pass because non-pane actions already use empty payload.

- [ ] **Step 4: Replace the empty File/New menu group**

In `Ibudo/IbudoApp.swift`, replace:

```swift
CommandGroup(replacing: .newItem) {}
```

with:

```swift
CommandGroup(replacing: .newItem) {
  newTabMenuButton
}
```

- This `CommandGroup(replacing: .newItem)` placement is intentionally under the native File menu.

- [ ] **Step 5: Add `newTabMenuButton`**

Add this property near `commandPaletteMenuButton`:

```swift
@ViewBuilder
fileprivate var newTabMenuButton: some View {
  let descriptor = Self.nativeMenuShortcutDescriptor(
    for: "workspace_tab.create",
    shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
  )
  let button = Button("New Tab") {
    dispatchViewMenuAction("workspace_tab.create")
  }

  Self.applyNativeMenuShortcut(button, descriptor: descriptor)
}
```

This intentionally reuses `dispatchViewMenuAction` so File menu selection, keyboard fallback suppression, tracing, activity recording, and post-dispatch observer behavior stay consistent.

- [ ] **Step 6: Run focused menu tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-cmd-t-menu-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorForNewTabUsesCommandT -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNewTabMenuRequestHasNoPayload
```

Expected: pass.

---

### Task 3: Verify Shortcut Dispatch Creates A Tab

**Files:**

- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`

- [ ] **Step 1: Add dispatch integration test**

Add this test to `CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`:

```swift
func testCmdTRoutesWorkspaceTabCreateThroughShortcutDispatch() throws {
  let dispatchedRequests = LockedBox<[ActionRequest]>([])
  let dispatcher = ActionDispatcher(
    registry: try ActionRegistry(
      descriptors: [
        ActionDescriptor(
          id: "workspace_tab.create",
          title: "New Tab",
          category: .workspaceTab,
          context: .workspace,
          sideEffects: [.mutatesSession],
          availability: { _, _ in .available },
          handler: { request, _, _ in
            dispatchedRequests.withValue { $0.append(request) }
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        )
      ])
  )
  let runtime = CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults),
    registry: dispatcher.registry,
    dispatcher: dispatcher
  )
  let event = Self.keyDownEvent(
    characters: "t",
    charactersIgnoringModifiers: "t",
    keyCode: 17,
    modifierFlags: [.command]
  )

  let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    event: event,
    keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-t"), isTextInput: false),
    runtime: runtime,
    routeContext: ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot()
    )
  )

  XCTAssertEqual(
    decision,
    .dispatch(ActionRequest(id: "workspace_tab.create"), ActionContextSnapshot())
  )
  XCTAssertEqual(dispatchedRequests.value, [ActionRequest(id: "workspace_tab.create")])
}
```

If `LockedBox` or `Self.keyDownEvent` has a different local helper name in this test file, use the existing helper already used by neighboring shortcut dispatch tests.

- [ ] **Step 2: Run the focused dispatch test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-cmd-t-dispatch CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testCmdTRoutesWorkspaceTabCreateThroughShortcutDispatch
```

Expected: pass.

---

### Task 4: Unit-Level Verification

**Files:**

- No new files.

- [ ] **Step 1: Run targeted unit suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-cmd-t-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/EffectiveShortcutMapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/WorkspaceTabActionTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testRuntimeRetainsWorkspaceTabStoreAndDispatchesWorkspaceTabActions
```

Expected: pass.

- [ ] **Step 2: Inspect git diff**

Run:

```bash
git diff -- IbudoStorage/Configuration/IbudoKeymap.swift Ibudo/IbudoApp.swift IbudoTests/Commands/EffectiveShortcutMapTests.swift IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift
```

Expected: only Cmd-T keymap, New Tab menu wiring, and focused tests changed.

## User-Owned Acceptance

The user will perform UI and integration checks:

1. File menu shows `New Tab` with Cmd-T.
2. Pressing Cmd-T creates a new app-managed workspace tab.
3. The new tab is selected.
4. Its first terminal pane is prepared/rendered.
5. Repeating Cmd-T creates additional selected tabs.
