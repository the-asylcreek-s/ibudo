# Ibudo Native Menu Shortcut Routing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restore native macOS menu shortcut rendering while keeping Ibudo shortcut dispatch single-route and exactly-once.

**Architecture:** `EffectiveShortcutMap` remains the source of truth for configured bindings. `IbudoApp` converts effective shortcuts into native SwiftUI menu key equivalents for display and AppKit capture, while keyboard-triggered menu actions route through the same shortcut route used by `AppShortcutMonitor`. A per-runtime event identity gate deduplicates shortcut dispatches by shortcut, window number, and timestamp.

**Tech Stack:** Swift 6, SwiftUI `Commands`, AppKit `NSEvent`, XCTest, existing Ibudo command routing and keymap modules.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Treat the user's reported behavior as the starting evidence for this plan.
- The user owns visual verification and interactive shortcut verification.
- If runtime logs are needed, ask the user to run the app and send logs; do not make the plan executor press shortcuts.
- Treat temporary debug logging as diagnostic code only; remove it before final verification.
- Keep mouse menu clicks on the direct `source: "menu"` path.
- Keep keyboard menu activations on the shortcut route with `source: "shortcut"`.
- Do not change default keymap semantics.
- Run `git diff --check` before reporting completion.

## Files

- Modify: `Ibudo/IbudoApp.swift`
  - Stop appending shortcut labels into menu titles.
  - Add native menu shortcut descriptor mapping from `EffectiveShortcutMap`.
  - Apply SwiftUI native keyboard shortcut metadata to bound menu rows.
  - Route keyboard-invoked menu actions through `CommandRoutingLaunchBootstrap.dispatchShortcutEvent`.
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Add keyboard event identity and deduplication.
  - Extract monitor shortcut dispatch into a reusable helper.
  - Make monitor and keyboard-menu paths share that helper.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
  - Cover clean menu titles, native descriptors, dedupe, AppKit-first routing, and mouse-event classification.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`
  - Update direct `CommandRoutingRuntime` construction for the new dedupe dependency.

No commits in this plan. Commit only if explicitly requested.

---

## Reference Check

Current code evidence:

- `Ibudo/IbudoApp.swift` still appends display labels through `menuTitle(_:for:shortcutMap:)`.
- `commandPaletteMenuButton` and `viewMenuCommandButton(_:)` dispatch menu actions directly with `source: "menu"`.
- `IbudoAppShell/Commands/AppShortcutMonitor.swift` already logs monitor route decisions and consumes `.dispatch` decisions by returning `nil`.
- `EffectiveShortcutMap.primaryShortcut(for:)` already exists and tests cover remaps and disabled bindings.
- SwiftUI menu rows need native keyboard shortcut metadata to render shortcuts in the right aligned macOS menu column.

The confirmed fix must be falsifiable in runtime: `ShortcutMonitor` may see the key first or AppKit may invoke the menu key equivalent first, but the action dispatch must happen once.

---

### Task 1: Record Known Evidence And Acceptance Ownership

**Files:**

- Verify only: `IbudoAppShell/Commands/AppShortcutMonitor.swift`
- Verify only: `Ibudo/IbudoApp.swift`

- [ ] **Step 1: Treat the reported behavior as input evidence**

Use these user-reported observations as the motivating evidence:

- Menu shortcut text currently appears inside menu titles instead of the native right-aligned shortcut column.
- Pressing configured shortcuts can still produce a system bell.
- Keyboard shortcuts can take both the shortcut-monitor path and the menu-action path.
- The target behavior is native menu rendering plus exactly-one keyboard dispatch.

Expected: no reproduction step is required before implementation.

- [ ] **Step 2: Verify the relevant current code paths**

Inspect the current code and confirm these facts before editing:

- `Ibudo/IbudoApp.swift` appends shortcut labels through `menuTitle(_:for:shortcutMap:)`.
- `commandPaletteMenuButton` dispatches direct menu actions with `source: "menu"`.
- `viewMenuCommandButton(_:)` dispatches direct menu actions with `source: "menu"`.
- `AppShortcutMonitor.handle(_:)` consumes `.dispatch` decisions by returning `nil`.
- `EffectiveShortcutMap.primaryShortcut(for:)` already exists and is not the primary missing feature.

Expected: the implementation focuses on native menu metadata and keyboard dispatch dedupe, not another source-of-truth rewrite.

- [ ] **Step 3: Define the user-provided runtime evidence needed after implementation**

When code and automated tests are complete, ask the user to verify the running app and report:

- Whether `Command Palette`, `Split Right`, and `Move Left` render shortcuts in the native right-aligned menu column.
- Whether `Command Palette` remains a clean title without an appended suffix.
- Whether pressing `cmd-p`, `cmd-d`, and `ctrl-option-left` produces a bell.
- Whether each key press dispatches exactly once.
- Any shortcut debug or trace log lines around those key presses.

Expected: the executor does not mark runtime acceptance complete until the user reports the visual and interactive results.

- [ ] **Step 4: Add temporary logs only if user-provided evidence is insufficient**

If automated tests pass but user logs cannot distinguish monitor dispatch from menu dispatch, add temporary diagnostic logs, send the build to the user, and ask the user to reproduce.

In `dispatchViewMenuAction(_:)`, add:

```swift
print("[DEBUG-pane-shortcut] menu enter action=\(actionID.rawValue) event=\(Self.debugCurrentMenuEventSummary())")
```

In the command palette menu button action, before creating the request, add:

```swift
print("[DEBUG-pane-shortcut] menu enter action=command_palette.open event=\(Self.debugCurrentMenuEventSummary())")
```

Add this helper inside `extension IbudoApp`:

```swift
static func debugCurrentMenuEventSummary() -> String {
  guard let event = NSApp.currentEvent else {
    return "none"
  }
  let characters = event.charactersIgnoringModifiers ?? ""
  let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue
  return "type=\(event.type.rawValue) chars=\(characters) keyCode=\(event.keyCode) mods=\(flags) window=\(event.windowNumber) timestamp=\(event.timestamp)"
}
```

Expected: temporary logs are added only to answer a specific unresolved evidence gap.

- [ ] **Step 5: Remove temporary diagnostic logs before final verification**

Remove `debugCurrentMenuEventSummary()` and the diagnostic print lines added in Step 4.

Expected: no diagnostic print code remains in `Ibudo/IbudoApp.swift`.

---

### Task 2: Add Native Menu Shortcut Descriptors

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Replace title-suffix tests with native descriptor tests**

Replace `testMenuTitleForCommandPaletteUsesDefaultEffectiveShortcut`, `testMenuTitleForCommandPaletteReflectsRemappedShortcut`, and suffix-only menu title expectations with:

```swift
func testMenuTitleForCommandPaletteStaysCleanWithDefaultShortcut() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )

  XCTAssertEqual(
    IbudoApp.menuTitle(
      "Command Palette",
      for: "command_palette.open",
      shortcutMap: runtime.shortcutMap
    ),
    "Command Palette"
  )
}

func testNativeMenuShortcutDescriptorForCommandPUsesCommandModifier() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )

  let descriptor = try XCTUnwrap(
    IbudoApp.nativeMenuShortcutDescriptor(
      for: "command_palette.open",
      shortcutMap: runtime.shortcutMap
    )
  )

  XCTAssertEqual(descriptor.key, .character("p"))
  XCTAssertEqual(descriptor.modifiers, [.command])
}

func testNativeMenuShortcutDescriptorForControlOptionLeftUsesArrowKey() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )

  let descriptor = try XCTUnwrap(
    IbudoApp.nativeMenuShortcutDescriptor(
      for: "pane.move_left",
      shortcutMap: runtime.shortcutMap
    )
  )

  XCTAssertEqual(descriptor.key, .leftArrow)
  XCTAssertEqual(descriptor.modifiers, [.control, .option])
}

func testNativeMenuShortcutDescriptorReflectsRemappedShortcut() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("cmd-shift-left"),
          value: .action("pane.move_left", payload: [:])
        )
      ])
    )
  )

  let descriptor = try XCTUnwrap(
    IbudoApp.nativeMenuShortcutDescriptor(
      for: "pane.move_left",
      shortcutMap: runtime.shortcutMap
    )
  )

  XCTAssertEqual(descriptor.key, .leftArrow)
  XCTAssertEqual(descriptor.modifiers, [.command, .shift])
}

func testDisabledShortcutProducesNoNativeMenuShortcutDescriptor() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("ctrl-option-left"),
          value: .disabled
        )
      ])
    )
  )

  XCTAssertNil(
    IbudoApp.nativeMenuShortcutDescriptor(
      for: "pane.move_left",
      shortcutMap: runtime.shortcutMap
    )
  )
}
```

- [ ] **Step 2: Run the red descriptor tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-descriptor-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMenuTitleForCommandPaletteStaysCleanWithDefaultShortcut -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorForCommandPUsesCommandModifier -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorForControlOptionLeftUsesArrowKey -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorReflectsRemappedShortcut -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testDisabledShortcutProducesNoNativeMenuShortcutDescriptor
```

Expected: fail because `nativeMenuShortcutDescriptor(for:shortcutMap:)` does not exist and `menuTitle` still appends suffixes.

- [ ] **Step 3: Add the native descriptor type and mapping**

Add near the menu helper methods in `Ibudo/IbudoApp.swift`:

```swift
struct NativeMenuShortcutDescriptor: Equatable {
  enum Key: Equatable {
    case character(Character)
    case leftArrow
    case rightArrow
    case upArrow
    case downArrow
    case tab
    case returnKey
    case escape
    case delete
    case space

    var keyEquivalent: KeyEquivalent {
      switch self {
      case .character(let character):
        KeyEquivalent(character)
      case .leftArrow:
        .leftArrow
      case .rightArrow:
        .rightArrow
      case .upArrow:
        .upArrow
      case .downArrow:
        .downArrow
      case .tab:
        .tab
      case .returnKey:
        .return
      case .escape:
        .escape
      case .delete:
        .delete
      case .space:
        KeyEquivalent(" ")
      }
    }
  }

  let key: Key
  let modifiers: EventModifiers
}
```

Replace `menuShortcutSuffix(for:shortcutMap:)` with:

```swift
static func nativeMenuShortcutDescriptor(
  for actionID: ActionID,
  shortcutMap: EffectiveShortcutMap?
) -> NativeMenuShortcutDescriptor? {
  guard let shortcut = shortcutMap?.primaryShortcut(for: actionID)?.shortcut else {
    return nil
  }
  return nativeMenuShortcutDescriptor(for: shortcut)
}

static func nativeMenuShortcutDescriptor(
  for shortcut: Shortcut
) -> NativeMenuShortcutDescriptor? {
  guard let components = Shortcut.components(from: shortcut.normalized) else {
    return nil
  }

  var modifiers = EventModifiers()
  for modifier in components.modifiers {
    switch modifier {
    case ShortcutModifierName.command:
      modifiers.insert(.command)
    case ShortcutModifierName.control:
      modifiers.insert(.control)
    case ShortcutModifierName.option:
      modifiers.insert(.option)
    case ShortcutModifierName.shift:
      modifiers.insert(.shift)
    default:
      return nil
    }
  }

  guard let key = nativeMenuShortcutKey(for: components.key) else {
    return nil
  }

  return NativeMenuShortcutDescriptor(key: key, modifiers: modifiers)
}

private static func nativeMenuShortcutKey(
  for key: String
) -> NativeMenuShortcutDescriptor.Key? {
  switch ShortcutKeyName.canonicalKey(for: key) {
  case ShortcutKeyName.leftArrow:
    .leftArrow
  case ShortcutKeyName.rightArrow:
    .rightArrow
  case ShortcutKeyName.upArrow:
    .upArrow
  case ShortcutKeyName.downArrow:
    .downArrow
  case ShortcutKeyName.tab:
    .tab
  case ShortcutKeyName.returnKey:
    .returnKey
  case ShortcutKeyName.escape:
    .escape
  case ShortcutKeyName.backspace, ShortcutKeyName.delete:
    .delete
  case ShortcutKeyName.space:
    .space
  default:
    key.count == 1 ? .character(Character(key)) : nil
  }
}
```

Change `menuTitle(_:for:shortcutMap:)` to:

```swift
static func menuTitle(
  _ title: String,
  for actionID: ActionID,
  shortcutMap: EffectiveShortcutMap?
) -> String {
  title
}
```

- [ ] **Step 4: Run the descriptor tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-descriptor-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMenuTitleForCommandPaletteStaysCleanWithDefaultShortcut -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorForCommandPUsesCommandModifier -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorForControlOptionLeftUsesArrowKey -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorReflectsRemappedShortcut -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testDisabledShortcutProducesNoNativeMenuShortcutDescriptor
```

Expected: pass.

---

### Task 3: Apply Native Shortcuts To Menu Rows

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add a focused helper test for native shortcut application data**

Add:

```swift
func testViewMenuCommandUsesNativeDescriptorDataFromEffectiveKeymap() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )
  let item = try XCTUnwrap(
    AppShellViewMenuDescriptor.paneOperations.first { $0.actionID == "pane.split_right" }
  )

  XCTAssertEqual(item.title, "Split Right")
  XCTAssertEqual(
    IbudoApp.menuTitle(item.title, for: item.actionID, shortcutMap: runtime.shortcutMap),
    "Split Right"
  )
  XCTAssertEqual(
    IbudoApp.nativeMenuShortcutDescriptor(
      for: item.actionID,
      shortcutMap: runtime.shortcutMap
    ),
    NativeMenuShortcutDescriptor(key: .character("d"), modifiers: [.command])
  )
}
```

- [ ] **Step 2: Run the focused test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-menu-data CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuCommandUsesNativeDescriptorDataFromEffectiveKeymap
```

Expected: pass after Task 2.

- [ ] **Step 3: Add a menu shortcut view helper**

Add inside `extension IbudoApp`:

```swift
@ViewBuilder
static func applyNativeMenuShortcut<V: View>(
  _ view: V,
  descriptor: NativeMenuShortcutDescriptor?
) -> some View {
  if let descriptor {
    view.keyboardShortcut(descriptor.key.keyEquivalent, modifiers: descriptor.modifiers)
  } else {
    view
  }
}
```

- [ ] **Step 4: Apply native shortcut metadata to command palette menu row**

Change `commandPaletteMenuButton` to a `@ViewBuilder` property:

```swift
@ViewBuilder
fileprivate var commandPaletteMenuButton: some View {
  let title = Self.menuTitle(
    "Command Palette",
    for: "command_palette.open",
    shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
  )
  let descriptor = Self.nativeMenuShortcutDescriptor(
    for: "command_palette.open",
    shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
  )

  Self.applyNativeMenuShortcut(
    Button(title) {
      dispatchCommandPaletteMenuAction()
    },
    descriptor: descriptor
  )
}
```

Add the extracted action:

```swift
fileprivate func dispatchCommandPaletteMenuAction() {
  if dispatchKeyboardMenuShortcutIfPresent() {
    return
  }

  guard let runtime else {
    return
  }
  let context = AppShellRouteContextProvider.currentActionContext()
  let request = ActionRequest(id: "command_palette.open")
  _ = RuntimeLaunchBootstrap.dispatchWithTrace(
    request,
    context: context,
    runtime: runtime.commandRoutingRuntime,
    source: "menu",
    tracing: ActionDispatchTraceContext(
      runtimeTraceRecorder: runtime.runtimeTraceRecorder,
      recorder: lifecycleRecorder,
      appendActivity: { result, request, context, traceContext in
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: runtime.activityEventStore,
          traceContext: traceContext,
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          recorder: lifecycleRecorder
        )
      }
    )
  )
}
```

- [ ] **Step 5: Apply native shortcut metadata to View menu rows**

Replace `viewMenuCommandButton(_:)` with:

```swift
@ViewBuilder
fileprivate func viewMenuCommandButton(_ item: AppShellViewMenuDescriptor.Item) -> some View {
  let shortcutMap = runtime?.commandRoutingRuntime.shortcutMap
  let descriptor = Self.nativeMenuShortcutDescriptor(for: item.actionID, shortcutMap: shortcutMap)
  let button = Button(viewMenuTitle(for: item)) {
    dispatchViewMenuAction(item.actionID)
  }
  .disabled(!isViewMenuActionAvailable(item.actionID))

  Self.applyNativeMenuShortcut(button, descriptor: descriptor)
}
```

- [ ] **Step 6: Run command routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-menu-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass or fail only on the still-unimplemented keyboard dedupe behavior from later tasks.

---

### Task 4: Add Shared Keyboard Shortcut Dispatch And Dedupe

**Files:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`

- [ ] **Step 1: Add dispatch counter test helpers**

Add near existing test helpers:

```swift
private final class DispatchCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var countValue = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return countValue
  }

  func increment() {
    lock.lock()
    defer { lock.unlock() }
    countValue += 1
  }
}
```

Add inside `CommandRoutingLaunchBootstrapTests`:

```swift
private func runtimeWithCountingAction(
  actionID: ActionID,
  shortcut: Shortcut,
  context: KeymapContext,
  counter: DispatchCounter
) throws -> CommandRoutingRuntime {
  let descriptor = ActionDescriptor(
    id: actionID,
    title: actionID.rawValue,
    category: .system,
    context: .workspace,
    payloadSchema: .empty,
    sideEffects: [],
    requiresConfirmation: false,
    recordsActivity: false,
    availability: { _ in .available },
    handler: { request, _ in
      counter.increment()
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  )

  return CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: context,
          shortcut: shortcut,
          value: .action(actionID, payload: [:])
        )
      ])
    ),
    registry: try ActionRegistry(descriptors: [descriptor])
  )
}
```

Update the file-level `keyEvent` helper to accept timestamp:

```swift
private func keyEvent(
  characters: String,
  modifierFlags: NSEvent.ModifierFlags,
  keyCode: UInt16,
  timestamp: TimeInterval = 0,
  windowNumber: Int = 0
) -> NSEvent {
  NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: modifierFlags,
    timestamp: timestamp,
    windowNumber: windowNumber,
    context: nil,
    characters: characters,
    charactersIgnoringModifiers: characters,
    isARepeat: false,
    keyCode: keyCode
  )!
}
```

- [ ] **Step 2: Write failing dedupe tests**

Add:

```swift
func testKeyboardInvokedMenuActionDoesNotDoubleDispatchAfterMonitorDispatch() throws {
  let counter = DispatchCounter()
  let runtime = try runtimeWithCountingAction(
    actionID: "command_palette.open",
    shortcut: Shortcut("cmd-p"),
    context: .workspace,
    counter: counter
  )
  let store = CommandRoutingMonitorStore()
  var createdMonitor: FakeCommandRoutingMonitor?

  CommandRoutingLaunchBootstrap.install(
    runtime: runtime,
    monitorStore: store,
    routeContext: { _ in .workspace },
    makeMonitor: { route, eventFilter in
      let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
      createdMonitor = monitor
      return monitor
    },
    recorder: InMemoryLifecycleRecorder()
  )

  let event = keyEvent(
    characters: "p",
    modifierFlags: [.command],
    keyCode: 35,
    timestamp: 42,
    windowNumber: 7
  )
  let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)

  _ = createdMonitor?.route(event: event, keyEvent: keyEvent)
  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    event: event,
    keyEvent: keyEvent,
    runtime: runtime,
    routeContext: .workspace,
    recorder: InMemoryLifecycleRecorder()
  )

  XCTAssertEqual(counter.count, 1)
}

func testKeyboardInvokedMenuActionRoutesOnceIfAppKitReceivesEventFirst() throws {
  let counter = DispatchCounter()
  let runtime = try runtimeWithCountingAction(
    actionID: "command_palette.open",
    shortcut: Shortcut("cmd-p"),
    context: .workspace,
    counter: counter
  )
  let store = CommandRoutingMonitorStore()
  var createdMonitor: FakeCommandRoutingMonitor?

  CommandRoutingLaunchBootstrap.install(
    runtime: runtime,
    monitorStore: store,
    routeContext: { _ in .workspace },
    makeMonitor: { route, eventFilter in
      let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
      createdMonitor = monitor
      return monitor
    },
    recorder: InMemoryLifecycleRecorder()
  )

  let event = keyEvent(
    characters: "p",
    modifierFlags: [.command],
    keyCode: 35,
    timestamp: 43,
    windowNumber: 7
  )
  let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)

  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    event: event,
    keyEvent: keyEvent,
    runtime: runtime,
    routeContext: .workspace,
    recorder: InMemoryLifecycleRecorder()
  )
  _ = createdMonitor?.route(event: event, keyEvent: keyEvent)

  XCTAssertEqual(counter.count, 1)
}

func testDistinctKeyboardEventsStillDispatchSeparately() throws {
  let counter = DispatchCounter()
  let runtime = try runtimeWithCountingAction(
    actionID: "command_palette.open",
    shortcut: Shortcut("cmd-p"),
    context: .workspace,
    counter: counter
  )
  let shortcutKeyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)

  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    event: keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 44,
      windowNumber: 7
    ),
    keyEvent: shortcutKeyEvent,
    runtime: runtime,
    routeContext: .workspace,
    recorder: InMemoryLifecycleRecorder()
  )
  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    event: keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 45,
      windowNumber: 7
    ),
    keyEvent: shortcutKeyEvent,
    runtime: runtime,
    routeContext: .workspace,
    recorder: InMemoryLifecycleRecorder()
  )

  XCTAssertEqual(counter.count, 2)
}
```

- [ ] **Step 3: Run the red dedupe tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-dedupe-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardInvokedMenuActionDoesNotDoubleDispatchAfterMonitorDispatch -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardInvokedMenuActionRoutesOnceIfAppKitReceivesEventFirst -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testDistinctKeyboardEventsStillDispatchSeparately
```

Expected: fail because `dispatchShortcutEvent` and the dedupe dependency do not exist.

- [ ] **Step 4: Add event identity and deduplicator**

Add to `Ibudo/CommandRoutingLaunchBootstrap.swift`:

```swift
struct ShortcutKeyboardEventIdentity: Equatable {
  let shortcut: Shortcut
  let windowNumber: Int
  let timestamp: TimeInterval

  init(event: NSEvent, shortcut: Shortcut) {
    self.shortcut = shortcut
    self.windowNumber = event.windowNumber
    self.timestamp = event.timestamp
  }
}

final class ShortcutKeyboardDispatchDeduplicator: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private var identities: [ShortcutKeyboardEventIdentity] = []

  init(limit: Int = 32) {
    self.limit = limit
  }

  func claim(event: NSEvent, keyEvent: ShortcutKeyEvent) -> Bool {
    let identity = ShortcutKeyboardEventIdentity(event: event, shortcut: keyEvent.shortcut)

    lock.lock()
    defer { lock.unlock() }

    if identities.contains(identity) {
      return false
    }

    identities.append(identity)
    if identities.count > limit {
      identities.removeFirst(identities.count - limit)
    }
    return true
  }
}
```

Add the dedupe dependency to `CommandRoutingRuntime`:

```swift
struct CommandRoutingRuntime {
  let shortcutMap: EffectiveShortcutMap
  let router: ShortcutRouter
  let dispatcher: ActionDispatcher
  let diagnostics: [ShortcutResolutionDiagnostic]
  let conflictDiagnostics: [ShortcutConflictDiagnostic]
  let keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator
}
```

Update both `CommandRoutingRuntime` construction sites to pass:

```swift
keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator()
```

- [ ] **Step 5: Extract reusable shortcut event dispatch**

Add to `CommandRoutingLaunchBootstrap`:

```swift
@discardableResult
static func dispatchShortcutEvent(
  event: NSEvent,
  keyEvent: ShortcutKeyEvent,
  runtime: CommandRoutingRuntime,
  routeContext: ShortcutRouteContext,
  runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
  recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
  recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
  appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil }
) -> ShortcutRouteDecision {
  let decision = runtime.router.route(
    keyEvent,
    context: routeContext
  )

  guard case .dispatch(let request, let context) = decision else {
    return decision
  }

  guard runtime.keyboardDispatchDeduplicator.claim(event: event, keyEvent: keyEvent) else {
    return decision
  }

  _ = RuntimeLaunchBootstrap.dispatchWithTrace(
    request,
    context: context,
    runtime: runtime,
    source: "shortcut",
    tracing: ActionDispatchTraceContext(
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder,
      appendActivity: { result, request, context, traceContext in
        recordDispatchResult(
          result,
          request: request,
          context: context,
          traceContext: traceContext,
          recorder: recorder,
          recordActivity: recordActivity
        )
        return appendActivity(result, request, context, traceContext)
      }
    )
  )

  return decision
}
```

Replace the inline routing body inside `install` with:

```swift
let routeContextSnapshot = routeContext(event)
return dispatchShortcutEvent(
  event: event,
  keyEvent: keyEvent,
  runtime: runtime,
  routeContext: routeContextSnapshot,
  runtimeTraceRecorder: runtimeTraceRecorder,
  recorder: recorder,
  recordActivity: recordActivity,
  appendActivity: appendActivity
)
```

- [ ] **Step 6: Run the dedupe tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-dedupe-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardInvokedMenuActionDoesNotDoubleDispatchAfterMonitorDispatch -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardInvokedMenuActionRoutesOnceIfAppKitReceivesEventFirst -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testDistinctKeyboardEventsStillDispatchSeparately
```

Expected: pass.

---

### Task 5: Route Keyboard Menu Activations And Preserve Mouse Clicks

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add keyboard-vs-mouse classification tests**

Add:

```swift
func testKeyboardMenuShortcutEventReadsCurrentKeyDownEvent() throws {
  let event = keyEvent(
    characters: "p",
    modifierFlags: [.command],
    keyCode: 35,
    timestamp: 46,
    windowNumber: 7
  )

  let result = try XCTUnwrap(IbudoApp.keyboardMenuShortcutEvent(from: event))

  XCTAssertIdentical(result.event, event)
  XCTAssertEqual(result.keyEvent, ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false))
}

func testMouseMenuActivationIsNotKeyboardShortcutEvent() throws {
  let event = try XCTUnwrap(
    NSEvent.mouseEvent(
      with: .leftMouseUp,
      location: .zero,
      modifierFlags: [],
      timestamp: 47,
      windowNumber: 7,
      context: nil,
      eventNumber: 1,
      clickCount: 1,
      pressure: 0
    )
  )

  XCTAssertNil(IbudoApp.keyboardMenuShortcutEvent(from: event))
}
```

- [ ] **Step 2: Run the red classification tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-menu-event-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardMenuShortcutEventReadsCurrentKeyDownEvent -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMouseMenuActivationIsNotKeyboardShortcutEvent
```

Expected: fail because `keyboardMenuShortcutEvent(from:)` does not exist.

- [ ] **Step 3: Add keyboard menu event detection**

Add inside `extension IbudoApp`:

```swift
struct KeyboardMenuShortcutEvent {
  let event: NSEvent
  let keyEvent: ShortcutKeyEvent
}

static func keyboardMenuShortcutEvent(from event: NSEvent?) -> KeyboardMenuShortcutEvent? {
  guard let event, event.type == .keyDown else {
    return nil
  }

  guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
    return nil
  }

  return KeyboardMenuShortcutEvent(event: event, keyEvent: keyEvent)
}
```

- [ ] **Step 4: Add menu action shortcut reroute helper**

Add:

```swift
fileprivate func dispatchKeyboardMenuShortcutIfPresent() -> Bool {
  guard let runtime else {
    return false
  }

  guard let shortcutEvent = Self.keyboardMenuShortcutEvent(from: NSApp.currentEvent) else {
    return false
  }

  let routeContext = AppShellRouteContextProvider.routeContext(shortcutEvent.event)
  _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
    event: shortcutEvent.event,
    keyEvent: shortcutEvent.keyEvent,
    runtime: runtime.commandRoutingRuntime,
    routeContext: routeContext,
    runtimeTraceRecorder: runtime.runtimeTraceRecorder,
    recorder: lifecycleRecorder,
    recordActivity: { _ in },
    appendActivity: { result, request, context, traceContext in
      ActivityLaunchRecorder.record(
        result,
        request: request,
        context: context,
        store: runtime.activityEventStore,
        traceContext: traceContext,
        runtimeTraceRecorder: runtime.runtimeTraceRecorder,
        recorder: lifecycleRecorder
      )
    }
  )

  return true
}
```

- [ ] **Step 5: Guard all menu action entry points**

At the top of `dispatchViewMenuAction(_:)`, add:

```swift
if dispatchKeyboardMenuShortcutIfPresent() {
  return
}
```

Confirm `dispatchCommandPaletteMenuAction()` added in Task 3 already has the same guard.

- [ ] **Step 6: Run classification and dedupe tests together**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-menu-event-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardMenuShortcutEventReadsCurrentKeyDownEvent -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testMouseMenuActivationIsNotKeyboardShortcutEvent -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardInvokedMenuActionDoesNotDoubleDispatchAfterMonitorDispatch -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testKeyboardInvokedMenuActionRoutesOnceIfAppKitReceivesEventFirst
```

Expected: pass.

---

### Task 6: Full Verification And Runtime Acceptance

**Files:**

- Verify: `Ibudo/IbudoApp.swift`
- Verify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Verify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- Verify: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`

- [ ] **Step 1: Run command routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-tests CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/EffectiveShortcutMapTests
```

Expected: pass.

- [ ] **Step 2: Run project check for touched files**

Run:

```bash
git diff --check
```

Expected: no whitespace errors.

- [ ] **Step 3: Build the app artifact for user runtime verification**

Run:

```bash
xcodebuild -project Ibudo.xcodeproj -scheme Ibudo -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-menu-shortcut-routing-acceptance CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES build
```

Expected: build succeeds and the app is available at `/tmp/ibudo-native-menu-shortcut-routing-acceptance/Build/Products/Debug/Ibudo.app`.

- [ ] **Step 4: Ask the user to verify native menu rendering**

Ask the user to open the built app, inspect the relevant menu, and report whether:

- `Command Palette` title is clean.
- `Command Palette` shows `cmd-p` in the native right-aligned shortcut column.
- `Split Right` shows `cmd-d` in the native right-aligned shortcut column.
- `Move Left` shows `ctrl-option-left` in the native right-aligned shortcut column.

Expected user report: no title contains an appended shortcut suffix like `Command Palette (cmd-p)`.

- [ ] **Step 5: Ask the user to verify shortcut behavior and provide logs**

Ask the user to press:

- `cmd-p`
- `cmd-d`
- `ctrl-option-left`

Ask the user to report:

- whether any key press produces a system bell
- whether each key press dispatches exactly once
- any trace/action log lines showing `action.source`
- whether any keyboard-triggered menu action dispatches with `source: "menu"`

Expected user report:

- no system bell
- exactly one action dispatch per key press
- trace/action source is `shortcut`
- no keyboard-triggered menu action dispatches with source `menu`

- [ ] **Step 6: Ask the user to verify remap and disabled binding behavior**

Ask the user to use a temporary keymap where `pane.move_left` is remapped to `cmd-shift-left`.

Expected user report:

- menu display changes from `ctrl-option-left` to `cmd-shift-left`
- `ctrl-option-left` no longer dispatches `pane.move_left`
- `cmd-shift-left` dispatches `pane.move_left` exactly once

Ask the user to use a temporary keymap where `ctrl-option-left` is disabled.

Expected user report:

- `Move Left` has no native menu shortcut display
- pressing `ctrl-option-left` does not dispatch `pane.move_left`

- [ ] **Step 7: Gate runtime acceptance on user confirmation**

Do not mark runtime acceptance complete until the user confirms the visual and interactive checks above or sends logs that explain the remaining mismatch.

Expected: final status distinguishes automated verification from user-confirmed runtime acceptance.
