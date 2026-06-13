# Native Shortcut Bridge Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep native SwiftUI menu key equivalents visible and non-beeping while ensuring keyboard shortcuts dispatch once through Ibudo's shortcut router with the originating window context.

**Architecture:** Add a narrow AppKit bridge for native key-equivalent events and a shared fallback suppressor for SwiftUI menu actions. The bridge routes keyboard events through `CommandRoutingLaunchBootstrap.dispatchShortcutEvent`, while menu closures remain only for direct menu selection.

**Tech Stack:** Swift, SwiftUI Commands, AppKit `NSEvent`, `NSWindow.performKeyEquivalent`, XCTest, existing Ibudo command-routing types.

---

## File Structure

- Create `Ibudo/NativeShortcutBridge.swift`
  - Owns AppKit key-equivalent interception.
  - Installs one `NSWindow.performKeyEquivalent(with:)` swizzle.
  - Calls a supplied `@MainActor (NSEvent) -> Bool` handler before falling through to AppKit.

- Modify `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Adds a native key-equivalent entry point that delegates to the existing shortcut dispatch path.
  - Adds a keyboard fallback suppressor keyed by shortcut event identity, independent of the later menu fallback window.
  - Keeps `dispatchShortcutEvent` as the single route that records handled shortcut identities.

- Modify `Ibudo/IbudoApp.swift`
  - Installs `NativeShortcutBridge` during app setup.
  - Updates command menu closures to suppress keyboard fallback before deriving a fresh menu context.
  - Leaves `.keyboardShortcut` attached to menu items.

- Modify `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
  - Covers duplicate suppression when the later SwiftUI menu action observes a different window.
  - Covers no suppression for direct menu clicks.

- Create `IbudoTests/NativeShortcutBridgeTests.swift`
  - Covers bridge consumption and fallback behavior without launching UI.

---

### Task 1: Add Native Shortcut Bridge Unit Tests

**Files:**

- Create: `IbudoTests/NativeShortcutBridgeTests.swift`
- Create later: `Ibudo/NativeShortcutBridge.swift`

- [ ] **Step 1: Write the failing tests**

Create `IbudoTests/NativeShortcutBridgeTests.swift`:

```swift
import AppKit
import XCTest
@testable import Ibudo

@MainActor
final class NativeShortcutBridgeTests: XCTestCase {
  func testKeyEquivalentReturnsTrueWhenShortcutRouterHandlesEvent() {
    let event = makeKeyDownEvent(key: "k", modifiers: [.command], keyCode: 40)
    let bridge = NativeShortcutBridge(handler: { handledEvent in
      XCTAssertEqual(handledEvent.keyCode, event.keyCode)
      XCTAssertEqual(
        handledEvent.modifierFlags.intersection(.deviceIndependentFlagsMask),
        event.modifierFlags.intersection(.deviceIndependentFlagsMask))
      return true
    })

    var fallbackCalled = false
    let handled = bridge.handleKeyEquivalent(event) {
      fallbackCalled = true
      return false
    }

    XCTAssertTrue(handled)
    XCTAssertFalse(fallbackCalled)
  }

  func testKeyEquivalentFallsThroughWhenShortcutRouterDoesNotHandleEvent() {
    let event = makeKeyDownEvent(key: "x", modifiers: [.command], keyCode: 7)
    let bridge = NativeShortcutBridge(handler: { _ in false })

    var fallbackCalled = false
    let handled = bridge.handleKeyEquivalent(event) {
      fallbackCalled = true
      return true
    }

    XCTAssertTrue(handled)
    XCTAssertTrue(fallbackCalled)
  }

  func testNonKeyDownFallsThrough() {
    let event = NSEvent.keyEvent(
      with: .keyUp,
      location: .zero,
      modifierFlags: [.command],
      timestamp: 123,
      windowNumber: 0,
      context: nil,
      characters: "k",
      charactersIgnoringModifiers: "k",
      isARepeat: false,
      keyCode: 40)!
    let bridge = NativeShortcutBridge(handler: { _ in
      XCTFail("keyUp should not route through shortcut handler")
      return true
    })

    var fallbackCalled = false
    let handled = bridge.handleKeyEquivalent(event) {
      fallbackCalled = true
      return false
    }

    XCTAssertFalse(handled)
    XCTAssertTrue(fallbackCalled)
  }

  private func makeKeyDownEvent(
    key: String,
    modifiers: NSEvent.ModifierFlags,
    keyCode: UInt16,
    timestamp: TimeInterval = 123
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifiers,
      timestamp: timestamp,
      windowNumber: 0,
      context: nil,
      characters: key,
      charactersIgnoringModifiers: key,
      isARepeat: false,
      keyCode: keyCode)!
  }
}
```

- [ ] **Step 2: Run the bridge tests to verify they fail**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-shortcut-bridge-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/NativeShortcutBridgeTests
```

Expected: fail to compile because `NativeShortcutBridge` does not exist.

- [ ] **Step 3: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 2: Implement Native Shortcut Bridge

**Files:**

- Create: `Ibudo/NativeShortcutBridge.swift`
- Test: `IbudoTests/NativeShortcutBridgeTests.swift`

- [ ] **Step 1: Add the bridge**

Create `Ibudo/NativeShortcutBridge.swift`:

```swift
import AppKit

@MainActor
public final class NativeShortcutBridge {
  public typealias Handler = @MainActor (NSEvent) -> Bool

  private static var installed = false
  private static var activeHandler: Handler?

  private let handler: Handler

  public init(handler: @escaping Handler) {
    self.handler = handler
  }

  public static func install(handler: @escaping Handler) {
    activeHandler = handler
    guard !installed else { return }
    installed = true

    let original = #selector(NSWindow.performKeyEquivalent(with:))
    let replacement = #selector(NSWindow.ibudo_performKeyEquivalent(with:))
    guard
      let originalMethod = class_getInstanceMethod(NSWindow.self, original),
      let replacementMethod = class_getInstanceMethod(NSWindow.self, replacement)
    else {
      return
    }
    method_exchangeImplementations(originalMethod, replacementMethod)
  }

  public func handleKeyEquivalent(
    _ event: NSEvent,
    fallback: () -> Bool
  ) -> Bool {
    guard event.type == .keyDown else {
      return fallback()
    }
    if handler(event) {
      return true
    }
    return fallback()
  }

  fileprivate static func handleInstalledKeyEquivalent(
    _ event: NSEvent,
    fallback: () -> Bool
  ) -> Bool {
    guard let activeHandler else {
      return fallback()
    }
    return NativeShortcutBridge(handler: activeHandler)
      .handleKeyEquivalent(event, fallback: fallback)
  }
}

extension NSWindow {
  @objc fileprivate func ibudo_performKeyEquivalent(with event: NSEvent) -> Bool {
    NativeShortcutBridge.handleInstalledKeyEquivalent(event) {
      ibudo_performKeyEquivalent(with: event)
    }
  }
}
```

- [ ] **Step 2: Add the new file to the app target**

Add `Ibudo/NativeShortcutBridge.swift` to the `Ibudo` target in `Ibudo.xcodeproj`.

- [ ] **Step 3: Run the bridge tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-shortcut-bridge-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/NativeShortcutBridgeTests
```

Expected: pass.

- [ ] **Step 4: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 3: Add Shortcut Fallback Suppression Tests

**Files:**

- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- Modify later: `Ibudo/CommandRoutingLaunchBootstrap.swift`

- [ ] **Step 1: Add tests for handled keyboard fallback suppression**

Append these tests to `CommandRoutingLaunchBootstrapTests`:

```swift
func testMenuKeyboardFallbackSuppressesAlreadyHandledShortcutAcrossWindowMismatch() throws {
  var openedContexts: [ActionContextSnapshot] = []
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    shellActions: BuiltInShellActions(
      openCommandPalette: { context in
        openedContexts.append(context)
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context")) }
    )
  )
  CommandRoutingLaunchBootstrap.install(runtime)
  defer { CommandRoutingLaunchBootstrap.resetForTesting() }

  let shortcutEvent = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4241,
    timestamp: 456
  )
  let fallbackEvent = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4251,
    timestamp: 456
  )
  let shortcutContext = ActionContextSnapshot(focusedWindowID: "4241")

  let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    shortcutEvent,
    context: shortcutContext
  )

  XCTAssertTrue(decision.didConsumeEvent)
  XCTAssertEqual(openedContexts.map(\.focusedWindowID), ["4241"])
  XCTAssertTrue(CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(fallbackEvent))
  XCTAssertEqual(openedContexts.map(\.focusedWindowID), ["4241"])
}

func testMenuKeyboardFallbackDoesNotSuppressDifferentTimestamp() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime()
  CommandRoutingLaunchBootstrap.install(runtime)
  defer { CommandRoutingLaunchBootstrap.resetForTesting() }

  let shortcutEvent = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4241,
    timestamp: 456
  )
  let unrelatedEvent = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4251,
    timestamp: 789
  )

  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    shortcutEvent,
    context: ActionContextSnapshot(focusedWindowID: "4241")
  )

  XCTAssertFalse(CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(unrelatedEvent))
}
```

If `makeKeyDownEvent` already exists in this test file, reuse it. Otherwise add:

```swift
private func makeKeyDownEvent(
  key: String,
  modifiers: NSEvent.ModifierFlags,
  keyCode: UInt16,
  windowNumber: Int,
  timestamp: TimeInterval
) -> NSEvent {
  NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: modifiers,
    timestamp: timestamp,
    windowNumber: windowNumber,
    context: nil,
    characters: key,
    charactersIgnoringModifiers: key,
    isARepeat: false,
    keyCode: keyCode)!
}
```

- [ ] **Step 2: Run the routing tests to verify they fail**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-shortcut-fallback-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMenuKeyboardFallbackSuppressesAlreadyHandledShortcutAcrossWindowMismatch -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMenuKeyboardFallbackDoesNotSuppressDifferentTimestamp
```

Expected: fail to compile because `consumeKeyboardMenuFallbackIfHandled` does not exist.

- [ ] **Step 3: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 4: Implement Shared Fallback Suppression

**Files:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add keyboard fallback identity storage**

In `Ibudo/CommandRoutingLaunchBootstrap.swift`, add this private type near the existing shortcut deduplication support:

```swift
private struct KeyboardMenuFallbackIdentity: Hashable {
  let keyCode: UInt16
  let charactersIgnoringModifiers: String
  let modifierFlags: UInt
  let timestamp: TimeInterval

  init?(_ event: NSEvent) {
    guard event.type == .keyDown else { return nil }
    keyCode = event.keyCode
    charactersIgnoringModifiers = (event.charactersIgnoringModifiers ?? "").lowercased()
    modifierFlags = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .function, .numericPad])
      .rawValue
    timestamp = event.timestamp
  }
}

@MainActor
private final class KeyboardMenuFallbackSuppressor {
  private var handled = Set<KeyboardMenuFallbackIdentity>()

  func recordHandled(_ event: NSEvent) {
    guard let identity = KeyboardMenuFallbackIdentity(event) else { return }
    handled.insert(identity)
  }

  func consumeIfHandled(_ event: NSEvent) -> Bool {
    guard let identity = KeyboardMenuFallbackIdentity(event) else { return false }
    return handled.remove(identity) != nil
  }

  func reset() {
    handled.removeAll()
  }
}
```

- [ ] **Step 2: Wire it into `CommandRoutingLaunchBootstrap`**

Add a static suppressor property:

```swift
@MainActor
private static let keyboardMenuFallbackSuppressor = KeyboardMenuFallbackSuppressor()
```

In `dispatchShortcutEvent`, after the shortcut route produces a consumed/handled dispatch decision, record the event:

```swift
if decision.didConsumeEvent {
  keyboardMenuFallbackSuppressor.recordHandled(event)
}
```

Use the actual local variable names in the function. The behavior must be: only record events when the shortcut route consumed the key event.

Add this public testable entry point:

```swift
@MainActor
public static func consumeKeyboardMenuFallbackIfHandled(_ event: NSEvent?) -> Bool {
  guard let event else { return false }
  return keyboardMenuFallbackSuppressor.consumeIfHandled(event)
}
```

Update `resetForTesting()` to clear this suppressor:

```swift
keyboardMenuFallbackSuppressor.reset()
```

- [ ] **Step 3: Run the routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-shortcut-fallback-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMenuKeyboardFallbackSuppressesAlreadyHandledShortcutAcrossWindowMismatch -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMenuKeyboardFallbackDoesNotSuppressDifferentTimestamp
```

Expected: pass.

- [ ] **Step 4: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 5: Route Native Key Equivalents Through Existing Shortcut Dispatch

**Files:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add a native key-equivalent routing test**

Append this test to `CommandRoutingLaunchBootstrapTests`:

```swift
func testNativeKeyEquivalentUsesEventWindowContext() throws {
  var openedContext: ActionContextSnapshot?
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    shellActions: BuiltInShellActions(
      openCommandPalette: { context in
        openedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context")) }
    )
  )
  CommandRoutingLaunchBootstrap.install(runtime)
  defer { CommandRoutingLaunchBootstrap.resetForTesting() }

  let event = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4241,
    timestamp: 456
  )
  let handled = CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
    event,
    context: ActionContextSnapshot(focusedWindowID: "4241")
  )

  XCTAssertTrue(handled)
  XCTAssertEqual(openedContext?.focusedWindowID, "4241")
}
```

- [ ] **Step 2: Add the native key-equivalent entry point**

In `Ibudo/CommandRoutingLaunchBootstrap.swift`, add:

```swift
@MainActor
public static func dispatchNativeKeyEquivalent(
  _ event: NSEvent,
  context: ActionContextSnapshot
) -> Bool {
  let decision = dispatchShortcutEvent(event, context: context)
  return decision.didConsumeEvent
}
```

Use the existing `dispatchShortcutEvent` return type and consumed-event property name. If the actual property is named differently, use the property already asserted by existing shortcut dispatch tests.

- [ ] **Step 3: Install the bridge in `IbudoApp`**

In `Ibudo/IbudoApp.swift`, where the shortcut monitor and route context provider are already wired, install the bridge once:

```swift
NativeShortcutBridge.install { event in
  guard let context = AppShellRouteContextProvider.shared.routeContext(for: event) else {
    return false
  }
  return CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
    event,
    context: context
  )
}
```

If `AppShellRouteContextProvider` is not exposed as `shared`, use the existing instance already used by `AppShortcutMonitor`. Do not derive context from `NSApp.keyWindow` in this bridge except through `routeContext(for:)`, because the fix depends on the original `event.window`.

- [ ] **Step 4: Run the focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-route-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/NativeShortcutBridgeTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeKeyEquivalentUsesEventWindowContext
```

Expected: pass.

- [ ] **Step 5: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 6: Suppress SwiftUI Menu Keyboard Fallbacks

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Update command-palette menu action**

In `Ibudo/IbudoApp.swift`, update `dispatchCommandPaletteMenuAction()` so keyboard fallback exits before computing a fresh context:

```swift
private func dispatchCommandPaletteMenuAction() {
  if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
    return
  }

  if CommandRoutingLaunchBootstrap.dispatchKeyboardMenuShortcutIfPresent() {
    return
  }

  let context = AppShellRouteContextProvider.currentActionContext()
  _ = CommandRoutingLaunchBootstrap.dispatch(
    ActionRequest(id: "command_palette.open"),
    context: context,
    source: "menu"
  )
}
```

Keep the existing action request/source names if they differ. The required ordering is:

1. suppress already-handled keyboard event
2. try existing keyboard menu shortcut dispatch
3. fallback to direct menu-click dispatch

- [ ] **Step 2: Update view menu action path**

In `Ibudo/IbudoApp.swift`, update `dispatchViewMenuAction()` with the same leading suppressor:

```swift
private func dispatchViewMenuAction(_ actionID: String) {
  if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
    return
  }

  if CommandRoutingLaunchBootstrap.dispatchKeyboardMenuShortcutIfPresent() {
    return
  }

  let context = AppShellRouteContextProvider.currentActionContext()
  _ = CommandRoutingLaunchBootstrap.dispatch(
    ActionRequest(id: actionID),
    context: context,
    source: "menu"
  )
}
```

Do not remove `.keyboardShortcut` from `commandPaletteMenuButton`, `viewMenuCommandButton`, or any native menu item. The key equivalent must remain attached for display and for AppKit's handled-key behavior.

- [ ] **Step 3: Run command routing and menu placement tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-menu-fallback-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests/testCommandPaletteMenuPlacementBelongsToViewMenu
```

Expected: pass.

- [ ] **Step 4: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 7: Add Trace Coverage For Duplicate Suppression

**Files:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add trace assertion test**

Append this test to `CommandRoutingLaunchBootstrapTests`:

```swift
func testSuppressedKeyboardMenuFallbackRecordsNoSecondDispatch() throws {
  var dispatchCount = 0
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    shellActions: BuiltInShellActions(
      openCommandPalette: { _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context")) }
    )
  )
  CommandRoutingLaunchBootstrap.install(runtime)
  defer { CommandRoutingLaunchBootstrap.resetForTesting() }

  let shortcutEvent = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4241,
    timestamp: 456
  )
  let menuFallbackEvent = makeKeyDownEvent(
    key: "k",
    modifiers: [.command],
    keyCode: 40,
    windowNumber: 4251,
    timestamp: 456
  )

  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    shortcutEvent,
    context: ActionContextSnapshot(focusedWindowID: "4241")
  )

  if !CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(menuFallbackEvent) {
    _ = CommandRoutingLaunchBootstrap.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "4251"),
      source: "menu"
    )
  }

  XCTAssertEqual(dispatchCount, 1)
}
```

- [ ] **Step 2: Add a lightweight trace event when suppression happens**

In `consumeKeyboardMenuFallbackIfHandled`, record an existing runtime trace event if the project already has a trace helper in this file. Use fields:

```swift
[
  "source": "menu",
  "suppressed": true,
  "reason": "keyboard_fallback_already_handled",
  "windowNumber": String(event.windowNumber),
  "keyCode": String(event.keyCode)
]
```

If `CommandRoutingLaunchBootstrap.swift` has no local trace helper at this point, skip the trace write and keep the suppression behavior. Do not add a new diagnostics dependency solely for this trace.

- [ ] **Step 3: Run the regression test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-menu-suppression-trace-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testSuppressedKeyboardMenuFallbackRecordsNoSecondDispatch
```

Expected: pass.

- [ ] **Step 4: Commit**

Do not commit unless the user explicitly requests it.

---

### Task 8: Final Focused Verification

**Files:**

- Test only

- [ ] **Step 1: Run focused shortcut routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-shortcut-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/NativeShortcutBridgeTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Expected: all selected tests pass.

- [ ] **Step 2: Run compile check for app target**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-shortcut-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: build succeeds.

- [ ] **Step 3: Hand off UI verification to user**

Ask the user to verify:

```text
1. Open two workspace tabs/windows where each has a different focused pane.
2. Trigger the move-pane shortcut from the first context.
3. Confirm only one shortcut dispatch appears in runtime trace.
4. Confirm no later menu dispatch appears for the same timestamp.
5. Confirm the moved pane belongs to the shortcut event's workspace tab.
6. Confirm the shortcut does not play the system bell.
7. Confirm direct menu clicks still run the selected menu command.
```

- [ ] **Step 4: Commit**

Do not commit unless the user explicitly requests it.

---

## Self-Review

- Spec coverage: the plan preserves native key equivalents, prevents the bell, keeps shortcut routing as source of truth, prevents stale/different-window menu fallback, and leaves UI verification to the user.
- Placeholder scan: no implementation step uses TBD/TODO wording. The only conditional is the trace hook, which is intentionally scoped to avoid adding a diagnostics dependency for this fix.
- Type consistency: `NativeShortcutBridge`, `dispatchNativeKeyEquivalent`, and `consumeKeyboardMenuFallbackIfHandled` are introduced before use.
