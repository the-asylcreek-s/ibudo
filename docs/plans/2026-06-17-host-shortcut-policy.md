# Host Shortcut Policy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Centralize host shortcut ownership so AppKit and Ibudo shortcuts cannot be swallowed by Ghostty, while terminal control keys such as `Ctrl-,` still reach tmux/shell input.

**Architecture:** Keep `NativeShortcutBridge` dispatch-only: handled Ibudo shortcuts return `true`, everything else returns `false` so AppKit can continue. Add a pure `HostShortcutPolicy` and use it at the Ghostty terminal key-equivalent boundary, where app/native-owned events make `AppTerminalView.performKeyEquivalent` return `false` before Ghostty binding lookup.

**Tech Stack:** Swift, AppKit `NSEvent`, SwiftUI app bootstrap, XCTest, Swift Testing, GhosttyTerminal wrapper.

---

## Baseline

Commit `34ea9c55` already fixes the immediate symptoms:

- `Cmd-Q` is hard-deferred in `AppTerminalView.performKeyEquivalent`.
- `Ctrl-,` preserves comma text when replayed to Ghostty.
- `ShortcutRouteContext.terminalFocused` is correctly populated from the focused pane.

This plan replaces the hard-coded `Cmd-Q` terminal check with a general host policy. It does not redesign `NativeShortcutBridge`.

Manual interaction acceptance is user-owned and intentionally not part of this executable plan.

## Files

- Create: `IbudoCommands/HostShortcutPolicy.swift`
  - Pure ownership policy built from `ShortcutRouteDecision`.
- Create: `IbudoTests/Commands/HostShortcutPolicyTests.swift`
  - Unit tests for standard app shortcuts, terminal control passthrough, Ibudo dispatch precedence, and native input.
- Modify: `vendor/libghostty-spm/Sources/GhosttyTerminal/Platform/AppKit/AppTerminalView+Input.swift`
  - Replaces hard-coded `Cmd-Q` defer logic with an injected host key-equivalent policy.
- Modify: `vendor/libghostty-spm/Tests/GhosttyKitTest/TerminalHardwareKeyRouterTests.swift`
  - Adds a direct `performKeyEquivalent` host-gate test.
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Adds a non-dispatching terminal key-equivalent query helper.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`
  - Adds tests for terminal gate decisions.
- Modify: `Ibudo/IbudoApp.swift`
  - Installs the terminal host gate.

No `project.yml` target-membership change is expected because `IbudoCommands` and `IbudoUnitTests` include source directories, but run `just generate` after adding new files so the generated `.xcodeproj` sees them.

Do not commit unless explicitly requested.

---

### Task 1: Add Pure Host Shortcut Policy

**Files:**

- Create: `IbudoCommands/HostShortcutPolicy.swift`
- Create: `IbudoTests/Commands/HostShortcutPolicyTests.swift`

- [ ] **Step 1: Write focused policy tests**

Create `IbudoTests/Commands/HostShortcutPolicyTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import XCTest

final class HostShortcutPolicyTests: XCTestCase {
  private let policy = HostShortcutPolicy()

  func testStandardMacShortcutsAreAppKitOwned() {
    let expectations: [(Shortcut, StandardMacCommand)] = [
      (Shortcut("cmd-q"), .quit),
      (Shortcut("cmd-h"), .hide),
      (Shortcut("cmd-option-h"), .hideOthers),
      (Shortcut("cmd-m"), .minimize),
    ]

    for (shortcut, command) in expectations {
      XCTAssertEqual(
        policy.resolve(
          request(
            shortcut: shortcut,
            routeDecision: .terminalPassthrough,
            source: .terminalKeyEquivalentQuery
          )
        ),
        .appKit(.standardMacCommand(command)),
        shortcut.normalized
      )
    }
  }

  func testIbudoDispatchStaysHostOwned() {
    let action = ActionRequest(id: "terminal.clear")
    let context = ActionContextSnapshot()

    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-k"),
          routeDecision: .dispatch(action, context),
          source: .terminalKeyEquivalentQuery
        )
      ),
      .dispatch(action, context)
    )
  }

  func testControlCommaRemainsTerminalInput() {
    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("ctrl-,"),
          routeDecision: .terminalPassthrough,
          source: .terminalKeyEquivalentQuery
        )
      ),
      .terminalInput
    )
  }

  func testNativeInputPassthroughKeepsNativeInputOwnership() {
    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-left"),
          routeDecision: .nativeInputPassthrough,
          source: .terminalKeyEquivalentQuery
        )
      ),
      .nativeInput
    )
  }

  func testTerminalQueryMarksDispatchAsHostOwnedWithoutExecutingIt() {
    let action = ActionRequest(id: "settings.open")
    let context = ActionContextSnapshot()

    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-,"),
          routeDecision: .dispatch(action, context),
          source: .terminalKeyEquivalentQuery
        )
      ),
      .dispatch(action, context)
    )
  }

  private func request(
    shortcut: Shortcut,
    routeDecision: ShortcutRouteDecision,
    source: HostShortcutSource
  ) -> HostShortcutRequest {
    HostShortcutRequest(
      keyEvent: ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
      routeContext: ShortcutRouteContext(
        activeContexts: [.terminalPane, .workspaceTab, .workspace],
        terminalFocused: true,
        actionContext: ActionContextSnapshot()
      ),
      routeDecision: routeDecision,
      source: source
    )
  }
}
```

- [ ] **Step 2: Run the expected red test**

Run:

```bash
just generate
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/HostShortcutPolicyTests
```

Expected: fail to compile because `HostShortcutPolicy` and related types do not exist.

- [ ] **Step 3: Add the policy implementation**

Create `IbudoCommands/HostShortcutPolicy.swift`:

```swift
import IbudoCore

public struct HostShortcutPolicy: Sendable {
  public init() {}

  public func resolve(_ request: HostShortcutRequest) -> HostShortcutDecision {
    switch request.routeDecision {
    case .handled(let owner):
      return .consume(HostShortcutOwner(owner))
    case .dispatch(let actionRequest, let context):
      return .dispatch(actionRequest, context)
    case .nativeInputPassthrough:
      return .nativeInput
    case .appKitPassthrough:
      return .appKit(nil)
    case .terminalPassthrough:
      if let command = StandardMacCommand(shortcut: request.keyEvent.shortcut) {
        return .appKit(.standardMacCommand(command))
      }
      return .terminalInput
    }
  }
}

public struct HostShortcutRequest: Equatable, Sendable {
  public let keyEvent: ShortcutKeyEvent
  public let routeContext: ShortcutRouteContext
  public let routeDecision: ShortcutRouteDecision
  public let source: HostShortcutSource

  public init(
    keyEvent: ShortcutKeyEvent,
    routeContext: ShortcutRouteContext,
    routeDecision: ShortcutRouteDecision,
    source: HostShortcutSource
  ) {
    self.keyEvent = keyEvent
    self.routeContext = routeContext
    self.routeDecision = routeDecision
    self.source = source
  }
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

  public init?(shortcut: Shortcut) {
    switch shortcut.normalized {
    case "cmd-q":
      self = .quit
    case "cmd-h":
      self = .hide
    case "cmd-option-h":
      self = .hideOthers
    case "cmd-m":
      self = .minimize
    default:
      return nil
    }
  }
}

private extension HostShortcutOwner {
  init(_ owner: ShortcutRouteOwner) {
    switch owner {
    case .shortcutRecorder:
      self = .shortcutRecorder
    case .modal:
      self = .modal
    case .commandPalette:
      self = .commandPalette
    case .composer:
      self = .composer
    }
  }
}
```

- [ ] **Step 4: Regenerate and run the focused green test**

Run:

```bash
just generate
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/HostShortcutPolicyTests
```

Expected: pass.

---

### Task 2: Replace Cmd-Q Hard-Code With Installed Host Gate

**Files:**

- Modify: `vendor/libghostty-spm/Sources/GhosttyTerminal/Platform/AppKit/AppTerminalView+Input.swift`
- Modify: `vendor/libghostty-spm/Tests/GhosttyKitTest/TerminalHardwareKeyRouterTests.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`
- Modify: `Ibudo/IbudoApp.swift`

This task is atomic. Do not stop, build, or commit after removing the hard-coded `Cmd-Q` terminal defer; continue through app gate installation before the first build.

- [ ] **Step 1: Add a direct terminal boundary test**

Replace the existing `app terminal view defers command quit key equivalent to app kit` test with:

```swift
@MainActor
@Test
func `perform key equivalent asks host policy before surface lookup`() throws {
    let previousPolicy = AppTerminalView.hostKeyEquivalentPolicy
    defer {
        AppTerminalView.hostKeyEquivalentPolicy = previousPolicy
    }

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    let view = AppTerminalView(frame: window.contentView?.bounds ?? .zero)
    window.contentView = view
    #expect(window.makeFirstResponder(view))

    let event = try #require(
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 1,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "q",
            charactersIgnoringModifiers: "q",
            isARepeat: false,
            keyCode: 0x0C
        )
    )

    var policyCallCount = 0
    AppTerminalView.hostKeyEquivalentPolicy = TerminalHostKeyEquivalentPolicy { received in
        policyCallCount += 1
        return received.keyCode == event.keyCode
    }

    #expect(!view.performKeyEquivalent(with: event))
    #expect(policyCallCount == 1)
}
```

This test must fail if `performKeyEquivalent` forgets to consult the host gate.

- [ ] **Step 2: Add focused bootstrap query tests**

Add these tests to `CommandRoutingLaunchBootstrapRouteTests`:

```swift
func testTerminalKeyEquivalentQueryDefersCommandQuitToHost() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )
  let event = keyEvent(characters: "q", modifierFlags: [.command], keyCode: 12)

  XCTAssertTrue(
    CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
      event: event,
      runtime: runtime,
      routeContext: .terminalFocusedForHostShortcutPolicyRouteTests
    )
  )
}

func testTerminalKeyEquivalentQueryDefersIbudoCommandCommaToHost() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )
  let event = keyEvent(characters: ",", modifierFlags: [.command], keyCode: 43)

  XCTAssertTrue(
    CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
      event: event,
      runtime: runtime,
      routeContext: .terminalFocusedForHostShortcutPolicyRouteTests
    )
  )
}

func testTerminalKeyEquivalentQueryAllowsControlCommaToTerminal() throws {
  let runtime = try CommandRoutingLaunchBootstrap.runtime(
    configuration: bootstrapResult(keymap: .defaults)
  )
  let event = keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43)

  XCTAssertFalse(
    CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
      event: event,
      runtime: runtime,
      routeContext: .terminalFocusedForHostShortcutPolicyRouteTests
    )
  )
}
```

Add this helper near the bottom of the same file:

```swift
extension ShortcutRouteContext {
  fileprivate static let terminalFocusedForHostShortcutPolicyRouteTests = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )
}
```

- [ ] **Step 3: Run the expected red checks**

Run:

```bash
swift test --package-path vendor/libghostty-spm --filter TerminalHardwareKeyRouterTests
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersCommandQuitToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersIbudoCommandCommaToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryAllowsControlCommaToTerminal
```

Expected: fail to compile because `TerminalHostKeyEquivalentPolicy`, `AppTerminalView.hostKeyEquivalentPolicy`, and `shouldDeferTerminalKeyEquivalentToHost` do not exist.

- [ ] **Step 4: Add the terminal host policy type and storage**

In `AppTerminalView+Input.swift`, above `extension AppTerminalView`, add:

```swift
    @MainActor
    public struct TerminalHostKeyEquivalentPolicy {
        public static let terminalFirst = TerminalHostKeyEquivalentPolicy { _ in false }

        private let shouldDefer: @MainActor (NSEvent) -> Bool

        public init(shouldDeferToHost: @escaping @MainActor (NSEvent) -> Bool) {
            shouldDefer = shouldDeferToHost
        }

        public func shouldDeferToHost(_ event: NSEvent) -> Bool {
            shouldDefer(event)
        }
    }

    @MainActor
    private enum TerminalHostKeyEquivalentPolicyStorage {
        static var current = TerminalHostKeyEquivalentPolicy.terminalFirst
    }
```

Add this property inside `extension AppTerminalView`:

```swift
        public static var hostKeyEquivalentPolicy: TerminalHostKeyEquivalentPolicy {
            get { TerminalHostKeyEquivalentPolicyStorage.current }
            set { TerminalHostKeyEquivalentPolicyStorage.current = newValue }
        }
```

- [ ] **Step 5: Replace the hard-coded terminal defer check**

In `performKeyEquivalent`, move the host check before `guard let surface` so the boundary test can verify that `performKeyEquivalent` asks the policy even when Ghostty has no surface:

```swift
            guard event.type == .keyDown else { return false }
            guard window?.firstResponder === self else { return false }

            if Self.hostKeyEquivalentPolicy.shouldDeferToHost(event) {
                return false
            }

            guard let surface else { return false }
```

Delete `static func shouldDeferAppKeyEquivalent(_ event: NSEvent) -> Bool`.

- [ ] **Step 6: Add the non-dispatching bootstrap query helper**

Add this helper to `CommandRoutingLaunchBootstrap` near `dispatchNativeKeyEquivalent`:

```swift
@MainActor
static func shouldDeferTerminalKeyEquivalentToHost(
  event: NSEvent,
  runtime: CommandRoutingRuntime,
  routeContext: ShortcutRouteContext
) -> Bool {
  guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
    return false
  }

  let routeDecision = runtime.router.route(keyEvent, context: routeContext)
  let hostDecision = HostShortcutPolicy().resolve(
    HostShortcutRequest(
      keyEvent: keyEvent,
      routeContext: routeContext,
      routeDecision: routeDecision,
      source: .terminalKeyEquivalentQuery
    )
  )

  switch hostDecision {
  case .terminalInput:
    return false
  case .dispatch, .consume, .appKit, .nativeInput:
    return true
  }
}
```

Do not execute dispatch from this helper. A `.dispatch` decision only means the terminal must defer because the shortcut is host-owned.

- [ ] **Step 7: Install the app gate**

Add to `Ibudo/IbudoApp.swift`:

```swift
import GhosttyTerminal
```

Inside `onWindowResolved`, after `AppShellRouteContextProvider.actionContextForWindow` is assigned and before `NativeShortcutBridge.install`, add:

```swift
        AppTerminalView.hostKeyEquivalentPolicy = TerminalHostKeyEquivalentPolicy { event in
          guard let runtime else {
            return false
          }
          return CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
            event: event,
            runtime: runtime.commandRoutingRuntime,
            routeContext: AppShellRouteContextProvider.routeContext(for: event)
          )
        }
```

Leave `NativeShortcutBridge.install { event in ... }` unchanged. Its current `false -> original AppKit fallback` behavior is required.

- [ ] **Step 8: Run focused checks and build once**

Run:

```bash
swift test --package-path vendor/libghostty-spm --filter TerminalHardwareKeyRouterTests
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersCommandQuitToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersIbudoCommandCommaToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryAllowsControlCommaToTerminal
xcodebuild build -project Ibudo.xcodeproj -scheme IbudoDebug -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected:

```text
TerminalHardwareKeyRouterTests pass, or the SwiftPM xctest-helper hang is recorded as inconclusive if it repeats after build output.
Focused component tests pass.
IbudoDebug build succeeds.
```

This is the only app build required in the plan because no source files change after this task.

---

### Task 3: Automated Regression Verification

**Files:**

- Verify only.

- [ ] **Step 1: Run pure policy tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoUnitTests/HostShortcutPolicyTests
```

Expected: pass.

- [ ] **Step 2: Run component routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-host-shortcut-policy CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersCommandQuitToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersIbudoCommandCommaToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryAllowsControlCommaToTerminal
```

Expected: pass.

- [ ] **Step 3: Run Ghostty focused tests**

Run:

```bash
swift test --package-path vendor/libghostty-spm --filter TerminalHardwareKeyRouterTests
```

Expected: pass, or record an xctest-helper hang as inconclusive if it repeats after build output.

No second app build is listed here because Task 2 already builds after the final source change. Rebuild only if a verification failure causes another source edit.

---

## Self-Review Checklist

- [ ] `HostShortcutPolicy` is pure and has no AppKit dependency.
- [ ] `ShortcutRouter` remains focused on keymap/context routing.
- [ ] The terminal key-equivalent query path does not dispatch actions.
- [ ] The native bridge still returns `false` for AppKit-owned shortcuts so main-menu handling can continue.
- [ ] Standard macOS app shortcuts make Ghostty return `false` before binding lookup.
- [ ] The Ghostty test directly exercises `AppTerminalView.performKeyEquivalent`.
- [ ] The host gate and app installation are implemented atomically, with no build checkpoint between removing the hard-coded `Cmd-Q` check and installing the app policy.
- [ ] Plain `Ctrl-*` remains terminal input unless Ibudo binds it.
- [ ] Ghostty wrapper contains no Ibudo-specific key names or action IDs.
- [ ] `focusedWindowID` fallback behavior in `dispatchNativeKeyEquivalent` is preserved.
- [ ] `just generate` is run after adding new files.
- [ ] No manual interaction testing is assigned to the agent.
- [ ] No temporary debug logging remains.
- [ ] No commits are created without explicit user request.
