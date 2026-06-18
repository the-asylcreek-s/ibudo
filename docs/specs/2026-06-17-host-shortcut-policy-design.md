# Host Shortcut Policy Design

Date: 2026-06-17

Task: App-owned shortcut policy for terminal key-equivalent routing

## Problem

Ibudo has three shortcut owners in the same event stream:

- Ibudo keymaps and modal state.
- AppKit menu and standard application commands.
- Ghostty terminal input and terminal-local bindings.

The immediate fixes are already in place:

- `Cmd-Q` is deferred by the terminal view before Ghostty binding lookup, so AppKit can quit the app.
- `Ctrl-,` remains terminal input and preserves its printable comma when replayed to Ghostty.
- Terminal focus is now reflected in `ShortcutRouteContext.terminalFocused`.

The broader design goal is to replace one-off terminal checks with an explicit host policy that decides whether Ghostty may inspect a key equivalent.

## Evidence

### AppKit Ordering

Apple's event flow sends key equivalents through the key window before the main menu. If `NSWindow.performKeyEquivalent` returns `false`, AppKit may still continue to `NSApp.mainMenu.performKeyEquivalent`. Returning `true` at the window layer after the original window implementation returned `false` can consume the event before the main menu sees it.

Design consequence: Ibudo must not fake success from the native window bridge just to keep Ghostty from seeing a shortcut. If a shortcut belongs to AppKit, the native bridge should let AppKit continue.

### Local References

`Documents/macterm` and `Documents/muxy` both protect `Cmd-Q`, `Cmd-H`, `Cmd-M`, and `Cmd-,` inside their Ghostty terminal views. Their terminal `performKeyEquivalent` implementations return `false` for app/system shortcuts, which lets AppKit/menu handling continue.

`Documents/cmux` has a broader event pipeline, but the same ownership rule appears: command-key shortcuts try host/menu routing before terminal fallback, while non-command terminal input stays terminal-first.

All three references leave `Ctrl-,` unreserved by default, so it can reach the terminal unless the host explicitly binds it.

## Decision

Add an Ibudo-owned `HostShortcutPolicy` that classifies already-routed shortcut events for host ownership.

Keep `ShortcutRouter` focused on Ibudo keymap/context routing:

```text
Does this event dispatch an Ibudo action, belong to a focused modal/native input state, or pass through?
```

Use `HostShortcutPolicy` for the terminal boundary:

```text
May Ghostty inspect this key equivalent?
```

The policy must not perform AppKit fallback itself. It only classifies ownership. AppKit continuation remains AppKit's job.

## Ownership Rules

The effective ownership model is:

```text
Ibudo dispatch/handled              -> host owns
native input passthrough            -> native input owns
AppKit passthrough                  -> AppKit owns
terminal passthrough + standard Cmd -> AppKit owns
terminal passthrough + non-reserved -> terminal owns
```

Terminal key-equivalent query behavior:

```text
host/AppKit/native owner -> AppTerminalView.performKeyEquivalent returns false
terminal owner           -> Ghostty may continue binding lookup
```

Native `NSWindow.performKeyEquivalent` behavior:

```text
Ibudo dispatch/handled -> return true
anything else          -> return false so original AppKit fallback continues
```

The native bridge must preserve the existing `focusedWindowID` fallback from `event.windowNumber` before dispatching.

## Reserved Standard Commands

The locked standard table is:

| Shortcut | Owner | Terminal behavior |
| --- | --- | --- |
| `cmd-q` | AppKit Quit | terminal defers |
| `cmd-h` | AppKit Hide | terminal defers |
| `cmd-option-h` | AppKit Hide Others | terminal defers |
| `cmd-m` | AppKit Minimize | terminal defers |

Ibudo/menu shortcuts such as `cmd-,` are host-owned through the keymap/menu route. If they are routed as Ibudo dispatch or AppKit passthrough, the terminal view must defer.

Do not reserve every `Cmd-*`. Ghostty and users may intentionally use command as terminal `Super` for terminal-local bindings. Only known host/AppKit shortcuts and active Ibudo bindings are host-owned.

Plain `Ctrl-*` defaults to terminal input unless Ibudo explicitly binds it. `Ctrl-,` must remain terminal input.

## Interface

The app-level policy should be pure and testable:

```swift
public struct HostShortcutPolicy: Sendable {
  public func resolve(_ request: HostShortcutRequest) -> HostShortcutDecision
}

public struct HostShortcutRequest: Equatable, Sendable {
  public let keyEvent: ShortcutKeyEvent
  public let routeContext: ShortcutRouteContext
  public let routeDecision: ShortcutRouteDecision
  public let source: HostShortcutSource
}

public enum HostShortcutSource: Equatable, Sendable {
  case localKeyDownMonitor
  case nativeKeyEquivalent
  case terminalKeyEquivalentQuery
}

public enum HostShortcutDecision: Equatable, Sendable {
  case dispatch(ActionRequest, ActionContextSnapshot)
  case consume(HostShortcutOwner)
  case appKit(HostShortcutOwner?)
  case nativeInput
  case terminalInput
}

public enum HostShortcutOwner: Equatable, Sendable {
  case shortcutRecorder
  case modal
  case commandPalette
  case composer
  case standardMacCommand(StandardMacCommand)
}

public enum StandardMacCommand: Equatable, Sendable {
  case quit
  case hide
  case hideOthers
  case minimize
}
```

`terminalKeyEquivalentQuery` must never dispatch. It only answers whether Ghostty may inspect the event.

## Ghostty Boundary

The Ghostty wrapper should expose a narrow host gate:

```swift
@MainActor
public struct TerminalHostKeyEquivalentPolicy {
  public static let terminalFirst = TerminalHostKeyEquivalentPolicy { _ in false }

  public init(shouldDeferToHost: @escaping @MainActor (NSEvent) -> Bool)

  public func shouldDeferToHost(_ event: NSEvent) -> Bool
}

extension AppTerminalView {
  public static var hostKeyEquivalentPolicy: TerminalHostKeyEquivalentPolicy
}
```

`AppTerminalView.performKeyEquivalent` should ask this gate before `keyIsBinding(event, on: surface)`:

```swift
if Self.hostKeyEquivalentPolicy.shouldDeferToHost(event) {
  return false
}
```

This keeps Ghostty generic. The vendored terminal package does not need to know about Ibudo keymaps, workspace panes, or standard macOS commands.

## Runtime Flow

### Local Key-Down Monitor

`AppShortcutMonitor` may keep using `ShortcutRouter` directly for now. Routing it through `HostShortcutPolicy` is acceptable later, but it is not required to fix terminal key-equivalent ownership.

### Native Key Equivalent

1. `NativeShortcutBridge` intercepts `NSWindow.performKeyEquivalent`.
2. The installed handler calls `CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent`.
3. Ibudo dispatch/handled returns `true`.
4. AppKit/native/terminal passthrough returns `false`.
5. `NativeShortcutBridge` then calls the original `NSWindow.performKeyEquivalent`.

Do not change this into a fallback-aware handler that can return `true` after original AppKit fallback returns `false`.

### Terminal Key Equivalent Query

1. `AppTerminalView.performKeyEquivalent` calls the host gate before Ghostty binding lookup.
2. Ibudo's installed gate asks `HostShortcutPolicy.resolve` with `source: .terminalKeyEquivalentQuery`.
3. `.terminalInput` lets Ghostty continue.
4. `.dispatch`, `.consume`, `.appKit`, and `.nativeInput` make Ghostty return `false`.

## Testing

Pure policy tests should cover:

- `cmd-q`, `cmd-h`, `cmd-option-h`, and `cmd-m` terminal-focused resolve to `.appKit`.
- `cmd-,`, `cmd-k`, `cmd-w`, and other default Ibudo bindings resolve to `.dispatch`.
- `ctrl-,` terminal-focused resolves to `.terminalInput`.
- Native text input and marked text resolve to `.nativeInput`.
- Modal, command palette, shortcut recorder, and composer ownership are preserved.
- `terminalKeyEquivalentQuery` never dispatches.

Ghostty wrapper tests should cover:

- Host gate returning `true` makes `performKeyEquivalent` return `false` before Ghostty binding lookup.
- Host gate returning `false` preserves existing Ghostty binding behavior.
- `Ctrl-,` continues to include printable comma text in terminal replay.

Runtime evidence should include:

- `Cmd-Q` quits `IbudoDebug` when terminal is focused.
- `Cmd-H` hides the app when terminal is focused.
- `Cmd-M` minimizes the window when terminal is focused.
- `Cmd-,` opens Settings when terminal is focused.
- `Ctrl-,` reaches tmux leader when terminal is focused.

## Out Of Scope

- A fully dynamic `NSMenu.performKeyEquivalent` introspection policy.
- Reserving every command-modified shortcut.
- Replacing the whole local key-down monitor.
- Changing Ghostty core binding semantics.
