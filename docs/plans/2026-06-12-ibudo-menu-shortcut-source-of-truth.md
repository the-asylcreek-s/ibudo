# Menu Shortcut Source Of Truth Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make menu shortcut labels derive from the effective Ibudo keymap, and make `ShortcutRouter` the sole keyboard dispatcher for keymap-owned actions.

**Architecture:** `ActionID` remains the shared command identity for menu clicks and shortcuts. `EffectiveShortcutMap` becomes the only shortcut lookup source for menu shortcut display. Keymap-owned menu items render shortcut labels but do not install SwiftUI `.keyboardShortcut` handlers; actual key presses stay owned by `ShortcutRouter`. Native menu key equivalents remain only for menu/system-owned actions that are not claimed by the keymap.

**Tech Stack:** Swift, SwiftUI `Commands`, AppKit events, XCTest, Ibudo action registry/keymap modules.

---

## File Map

- Modify: `IbudoCommands/ShortcutResolution.swift`
  - Add an action-oriented lookup API on `EffectiveShortcutMap`.
- Modify: `IbudoTests/Commands/EffectiveShortcutMapTests.swift`
  - Cover lookup by `ActionID`, remaps, disabled bindings, and duplicate contexts.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  - Remove `AppShellViewMenuShortcutDescriptor`.
- Modify: `Ibudo/IbudoApp.swift`
  - Derive menu shortcut suffixes from `runtime.commandRoutingRuntime.shortcutMap`.
  - Remove `.keyboardShortcut(...)` from keymap-owned menu commands: currently command palette and panes-layout View menu commands.
  - Remove menu-dispatch suppressor checks once menu key equivalents no longer duplicate shortcut dispatch.
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Remove `MenuBackedShortcutDispatchSuppressor` and monitor-side recording.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
  - Replace hardcoded shortcut descriptor and suppressor assertions with effective-keymap/menu-label and single-dispatch behavior.

No commits in this plan. Commit only if explicitly requested.

---

## Reference Check

Observed Ibudo evidence:

- The attached trace shows one physical `cmd-d` event taking both paths: `monitor route ... dispatch(pane.split_right)` and then `menu enter action=pane.split_right` with the same window number and timestamp.
- `AppShortcutMonitor` consumes the key event by returning `nil`, but SwiftUI command/menu key-equivalent handling still invokes the menu action for the same event.
- `MenuBackedShortcutDispatchSuppressor` is therefore compensating after the duplicate dispatch has already been created.

External and local references support this direction:

- Apple: SwiftUI `.keyboardShortcut` on commands creates a real key-equivalent dispatch path, not a label-only affordance.
- Zed: menu rows are action-backed, and key bindings live in the keymap.
- Warp: keymap-owned keystrokes bypass default menu key-equivalent handling unless they intentionally trigger a menu-backed custom action.
- Macterm and Muxy: app shortcut handling is centralized through one key route.
- Ghostty and cmux: when native menu key equivalents exist, they are synced/cleared from configuration and routed deliberately.

Ibudo's pane commands and command palette are keymap-owned actions, so this task uses the conservative single-dispatch approach: show configured shortcuts in menu labels, but do not install a second native key-equivalent dispatcher for those actions.

---

### Task 1: Add Effective Shortcut Lookup By Action

**Files:**

- Modify: `IbudoCommands/ShortcutResolution.swift`
- Test: `IbudoTests/Commands/EffectiveShortcutMapTests.swift`

- [ ] **Step 1: Write failing tests**

Add tests after `testDisabledBindingDoesNotClaimShortcutOrEmitDiagnostics`.

```swift
func testFindsResolvedShortcutForActionID() throws {
  let result = EffectiveShortcutMap.build(
    keymap: .defaults,
    registry: try ActionRegistry.builtIns()
  )

  XCTAssertEqual(
    result.map.primaryShortcut(for: "pane.move_left")?.shortcut,
    Shortcut("ctrl-option-left")
  )
}

func testDisabledBindingRemovesActionShortcutLookup() throws {
  let result = EffectiveShortcutMap.build(
    keymap: IbudoKeymap(bindings: [
      KeymapBinding(
        context: .terminalPane,
        shortcut: Shortcut("ctrl-option-left"),
        value: .disabled
      )
    ]),
    registry: try ActionRegistry.builtIns()
  )

  XCTAssertNil(result.map.primaryShortcut(for: "pane.move_left"))
}

func testActionShortcutLookupUsesLatestRemap() throws {
  let result = EffectiveShortcutMap.build(
    keymap: IbudoKeymap(bindings: [
      KeymapBinding(
        context: .terminalPane,
        shortcut: Shortcut("ctrl-option-left"),
        value: .disabled
      ),
      KeymapBinding(
        context: .terminalPane,
        shortcut: Shortcut("cmd-shift-left"),
        value: .action("pane.move_left", payload: [:])
      ),
    ]),
    registry: try ActionRegistry.builtIns()
  )

  XCTAssertEqual(
    result.map.primaryShortcut(for: "pane.move_left")?.shortcut,
    Shortcut("cmd-shift-left")
  )
}
```

- [ ] **Step 2: Run the focused tests and confirm failure**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/EffectiveShortcutMapTests
```

Expected: fail because `primaryShortcut(for:)` does not exist.

- [ ] **Step 3: Add minimal lookup API**

In `EffectiveShortcutMap`, after `allBindings()`:

```swift
public func shortcuts(for actionID: ActionID) -> [ResolvedShortcut] {
  allBindings().filter { $0.actionID == actionID }
}

public func primaryShortcut(for actionID: ActionID) -> ResolvedShortcut? {
  shortcuts(for: actionID).first
}
```

- [ ] **Step 4: Run the focused tests and confirm pass**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/EffectiveShortcutMapTests
```

Expected: pass.

---

### Task 2: Remove Hardcoded View Menu Shortcut Descriptor

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Replace descriptor test with absence of duplicated source**

Remove `testMovePaneMenuItemsExposeShortcutDescriptors`.

Add:

```swift
func testViewMenuPaneCommandsDoNotOwnShortcutDefinitions() {
  XCTAssertEqual(
    AppShellViewMenuDescriptor.paneOperations.map(\.actionID.rawValue).contains("pane.move_left"),
    true
  )
}
```

- [ ] **Step 2: Run test and confirm current descriptor still exists**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuPaneCommandsDoNotOwnShortcutDefinitions
```

Expected: pass. This is a characterization step before removing the duplicate type.

- [ ] **Step 3: Delete the duplicate descriptor**

Remove this enum from `AppShellView.swift`:

```swift
public enum AppShellViewMenuShortcutDescriptor {
  public static func shortcut(for actionID: ActionID) -> String? {
    switch actionID.rawValue {
    case "pane.focus_left":
      "cmd-option-left"
    case "pane.focus_right":
      "cmd-option-right"
    case "pane.focus_up":
      "cmd-option-up"
    case "pane.focus_down":
      "cmd-option-down"
    case "pane.move_left":
      "ctrl-option-left"
    case "pane.move_right":
      "ctrl-option-right"
    case "pane.move_up":
      "ctrl-option-up"
    case "pane.move_down":
      "ctrl-option-down"
    case "pane.split_right":
      "cmd-d"
    case "pane.split_down":
      "cmd-shift-d"
    case "pane.toggle_maximize":
      "cmd-option-return"
    case "pane.close":
      "cmd-w"
    case "workspace_tab.previous":
      "ctrl-shift-tab"
    case "workspace_tab.next":
      "ctrl-tab"
    default:
      nil
    }
  }
}
```

- [ ] **Step 4: Run command routing tests and confirm compile failure points to `IbudoApp.swift`**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: compile fails where `IbudoApp.swift` references `AppShellViewMenuShortcutDescriptor`.

---

### Task 3: Derive Menu Shortcut Labels From Effective Keymap

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add tests for effective display behavior**

Add to `CommandRoutingLaunchBootstrapTests`:

```swift
func testViewMenuShortcutSuffixUsesEffectiveKeymap() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )

  XCTAssertEqual(
    IbudoApp.menuShortcutSuffix(
      for: "pane.move_left",
      shortcutMap: runtime.shortcutMap
    ),
    "⌃⌥←"
  )
}

func testViewMenuShortcutSuffixReflectsRemappedKeymap() throws {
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

  XCTAssertEqual(
    IbudoApp.menuShortcutSuffix(
      for: "pane.move_left",
      shortcutMap: runtime.shortcutMap
    ),
    "⇧⌘←"
  )
}

func testViewMenuShortcutSuffixIsNilWhenActionUnbound() throws {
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
    IbudoApp.menuShortcutSuffix(
      for: "pane.move_left",
      shortcutMap: runtime.shortcutMap
    )
  )
}

func testCommandPaletteShortcutSuffixUsesEffectiveKeymap() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )

  XCTAssertEqual(
    IbudoApp.menuShortcutSuffix(
      for: "command_palette.open",
      shortcutMap: runtime.shortcutMap
    ),
    "⌘P"
  )
}
```

- [ ] **Step 2: Run tests and confirm failure**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testViewMenuShortcutSuffixUsesEffectiveKeymap -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testCommandPaletteShortcutSuffixUsesEffectiveKeymap
```

Expected: fail because `IbudoApp.menuShortcutSuffix` does not exist.

- [ ] **Step 3: Add display helpers**

In `IbudoApp.swift`, add static helpers in `extension IbudoApp`:

```swift
static func menuShortcutSuffix(
  for actionID: ActionID,
  shortcutMap: EffectiveShortcutMap
) -> String? {
  guard let shortcut = shortcutMap.primaryShortcut(for: actionID)?.shortcut else {
    return nil
  }
  return displayLabel(for: shortcut)
}

static func displayLabel(for shortcut: Shortcut) -> String {
  guard let components = Shortcut.components(from: shortcut.normalized) else {
    return shortcut.normalized
  }

  let modifiers = components.modifiers.map { modifier in
    switch modifier {
    case ShortcutModifierName.command:
      "⌘"
    case ShortcutModifierName.control:
      "⌃"
    case ShortcutModifierName.option:
      "⌥"
    case ShortcutModifierName.shift:
      "⇧"
    default:
      modifier
    }
  }.joined()

  let key: String
  switch components.key {
  case ShortcutKeyName.leftArrow:
    key = "←"
  case ShortcutKeyName.rightArrow:
    key = "→"
  case ShortcutKeyName.upArrow:
    key = "↑"
  case ShortcutKeyName.downArrow:
    key = "↓"
  case ShortcutKeyName.returnKey:
    key = "↩"
  case ShortcutKeyName.tab:
    key = "⇥"
  default:
    key = components.key.uppercased()
  }

  return modifiers + key
}
```

- [ ] **Step 4: Change menu button label derivation**

Replace `viewMenuCommandButton(_:)` with:

```swift
@ViewBuilder
fileprivate func viewMenuCommandButton(_ item: AppShellViewMenuDescriptor.Item) -> some View {
  Button(viewMenuTitle(for: item), action: {
    dispatchViewMenuAction(item.actionID)
  })
  .disabled(!isViewMenuActionAvailable(item.actionID))
}

fileprivate func viewMenuTitle(for item: AppShellViewMenuDescriptor.Item) -> String {
  guard let runtime,
    let shortcut = Self.menuShortcutSuffix(
      for: item.actionID,
      shortcutMap: runtime.commandRoutingRuntime.shortcutMap
    )
  else {
    return item.title
  }
  return "\(item.title) (\(shortcut))"
}
```

- [ ] **Step 5: Delete native key-equivalent conversion**

Remove `viewMenuShortcut(for:)` from `IbudoApp.swift`.

Also confirm `viewMenuCommandButton(_:)` no longer calls `.keyboardShortcut(...)`. Pane View menu buttons should be click-only action dispatchers.

- [ ] **Step 6: Remove command palette native key-equivalent ownership**

In `commandPaletteMenuButton`, remove the `MenuBackedShortcutDispatchSuppressor.shouldSuppressMenuDispatch(...)` branch and remove:

```swift
.keyboardShortcut("p", modifiers: [.command])
```

The command palette menu item should still dispatch `command_palette.open` when clicked. Pressing `cmd-p` should be handled by `ShortcutRouter`.

- [ ] **Step 7: Run focused tests and confirm pass**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass.

---

### Task 4: Remove Menu Suppressor And Verify Router Ownership

**Files:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Add router ownership tests**

Add:

```swift
func testRemappedPaneShortcutDispatchesThroughShortcutRouter() throws {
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

  XCTAssertEqual(
    runtime.router.route(
      ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-left"), isTextInput: false),
      context: .terminalPane
    ),
    .dispatch(ActionRequest(id: "pane.move_left"), ActionContextSnapshot())
  )
}

func testOldPaneShortcutPassesThroughAfterRemap() throws {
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

  XCTAssertEqual(
    runtime.router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-option-left"), isTextInput: false),
      context: .terminalPane
    ),
    .appKitPassthrough
  )
}
```

- [ ] **Step 2: Run focused tests**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testRemappedPaneShortcutDispatchesThroughShortcutRouter -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests/testOldPaneShortcutPassesThroughAfterRemap
```

Expected: pass.

- [ ] **Step 3: Delete the menu-backed suppressor**

Remove `MenuBackedShortcutDispatchSuppressor` from `CommandRoutingLaunchBootstrap.swift`.

Remove this monitor-side recording block from the `.dispatch` path:

```swift
MenuBackedShortcutDispatchSuppressor.recordShortcutDispatch(
  actionID: action.id,
  event: event
)
```

Remove all `MenuBackedShortcutDispatchSuppressor.shouldSuppressMenuDispatch(...)` branches from `IbudoApp.swift`. Menu click handlers should dispatch directly because they no longer own native key equivalents for keymap-owned actions.

Remove suppressor reset and suppressor-specific tests from `CommandRoutingLaunchBootstrapTests`.

- [ ] **Step 4: Confirm suppressor and duplicate key equivalents are gone**

Run:

```bash
rg -n "MenuBackedShortcutDispatchSuppressor|menu suppress|\\.keyboardShortcut\\(" /Users/asyl/Documents/ibudo/Ibudo/IbudoApp.swift /Users/asyl/Documents/ibudo/Ibudo/CommandRoutingLaunchBootstrap.swift /Users/asyl/Documents/ibudo/IbudoTests/CommandRoutingLaunchBootstrapTests.swift
```

Expected: no matches.

- [ ] **Step 5: Run focused tests**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass.

---

### Task 5: Final Verification

**Files:**

- No additional edits unless verification exposes a failure.

- [ ] **Step 1: Run focused command/keymap tests**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/EffectiveShortcutMapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass.

- [ ] **Step 2: Run panes-layout related tests**

Run:

```bash
xcodebuild test -scheme Ibudo -only-testing:IbudoTests/PaneActionTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
```

Expected: pass.

- [ ] **Step 3: Inspect remaining duplicate shortcut sources**

Run:

```bash
rg -n "AppShellViewMenuShortcutDescriptor|viewMenuShortcut\\(|MenuBackedShortcutDispatchSuppressor|menu suppress|\\.keyboardShortcut\\(" /Users/asyl/Documents/ibudo/Ibudo/IbudoApp.swift /Users/asyl/Documents/ibudo/Ibudo/CommandRoutingLaunchBootstrap.swift /Users/asyl/Documents/ibudo/IbudoAppShell/AppChrome/AppShellView.swift /Users/asyl/Documents/ibudo/IbudoTests/CommandRoutingLaunchBootstrapTests.swift
```

Expected: no matches.

- [ ] **Step 4: Runtime trace check**

Run the app with pane shortcut debug logging enabled, focus a terminal pane, and press `cmd-d`.

Expected log shape:

```text
[DEBUG-pane-shortcut] monitor route shortcut=cmd-d ... decision=dispatch(pane.split_right)
[DEBUG-pane-shortcut] monitor consume shortcut=cmd-d
```

Expected absence:

```text
[DEBUG-pane-shortcut] menu enter action=pane.split_right ...
[DEBUG-pane-shortcut] menu suppress action=pane.split_right ...
```

---

## Acceptance Criteria

- Menu entries still dispatch the same `ActionID` on click.
- Keymap-owned menu shortcut suffixes come from `EffectiveShortcutMap`.
- Remapping `pane.move_left` changes the displayed View menu suffix.
- Disabling `pane.move_left` removes the displayed View menu suffix.
- Pressing pane-operation shortcuts dispatches through `ShortcutRouter`.
- Pressing `cmd-p` dispatches `command_palette.open` through `ShortcutRouter`.
- Keymap-owned menu items no longer install a second native keyboard dispatcher.
- `MenuBackedShortcutDispatchSuppressor` is removed.
- No commits are created unless explicitly requested.
