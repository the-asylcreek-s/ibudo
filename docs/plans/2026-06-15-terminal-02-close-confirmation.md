# Terminal Close Confirmation Predicate Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace Ibudo's blanket close confirmation for every running Ghostty terminal with Ghostty's own per-surface close/quit confirmation predicate.

**Architecture:** Keep close routing unchanged: `PaneActionRuntimeDispatch` asks `TerminalRuntimeRegistry.close`, and the Ghostty adapter returns either `.closed` or `.requiresConfirmation`. Move the policy decision inside `GhosttyTerminalRuntimeAdapter.close` from `handle.state == .running` to `GhosttyTerminal`/`GhosttyKit` surface state, with a small injectable predicate seam for deterministic unit tests. If the resolved `GhosttyTerminal` package does not expose the predicate, expose it in the Ghostty SPM wrapper before changing Ibudo.

**Tech Stack:** Swift 6, AppKit, XCTest, Xcode project `Ibudo.xcodeproj`, SwiftPM dependency `Lakr233/libghostty-spm` 1.2.3, Ghostty embedded API `ghostty_surface_needs_confirm_quit`.

---

## Current Evidence

- Ibudo currently prompts for any running Ghostty terminal in `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:122-129`.
- The existing prompt factory is `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:271-280`.
- Close routing already preserves dynamic runtime confirmation in `/Users/asyl/Documents/ibudo/Ibudo/PaneActionRuntimeDispatch.swift:105-123`; no routing change is needed.
- Shell-exit routing bypasses close confirmation in `/Users/asyl/Documents/ibudo/Ibudo/TerminalExitRouter.swift:113-155`; no shell-exit change is needed.
- macterm calls `ghostty_surface_needs_confirm_quit(surface)` in `/Users/asyl/Documents/macterm/Macterm/Views/Terminal/GhosttyTerminalNSView.swift:307-309`.
- Ghostty exposes the embedded C symbol in `/Users/asyl/Documents/ghostty/src/apprt/embedded.zig:1593-1596`, backed by `/Users/asyl/Documents/ghostty/src/Surface.zig:936-950`.
- Current Ibudo pin is `libghostty-spm` 1.2.3 at revision `df168f41e5a22b319c184e40f021895746ad4e8f` in `/Users/asyl/Documents/ibudo/Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- The current local `libghostty-spm` checkout does not expose `needsConfirmQuit` under `Sources/GhosttyTerminal`.

## File Map

- Modify `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`: add a close-confirm predicate seam and use Ghostty's predicate in `close(_:reason:)`.
- Modify `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`: replace the blanket-confirmation adapter test with predicate-driven tests.
- Verify unchanged `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`: confirms routing still honors `.requiresConfirmation`, confirmed retry, mismatch, and shell-exit bypass behavior.
- Do not modify `/Users/asyl/Documents/ibudo/Ibudo/PaneActionRuntimeDispatch.swift`.
- Do not modify `/Users/asyl/Documents/ibudo/Ibudo/TerminalExitRouter.swift`.
- Fallback dependency files, only if the Ghostty SPM wrapper lacks a public predicate:
  - `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal/Surface/TerminalSurface.swift`
  - `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal/Platform/AppKit/AppTerminalView.swift`

## Task 1: Confirm the Ghostty Swift API Boundary

**Files:**
- Read: `/Users/asyl/Documents/ibudo/Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
- Read: `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal`

- [ ] **Step 1: Check for a public high-level predicate**

Run:

```bash
rg -n "public .*needsConfirmQuit|open .*needsConfirmQuit" /Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal
```

Expected on current pin: exit code `1` with no output.

If this prints a public or open predicate on `TerminalView`, `AppTerminalView`, or `TerminalSurface`, use that API in Task 4 and skip Task 2.

- [ ] **Step 2: Check whether lower-level surface access is public**

Run:

```bash
rg -n "public .*surface|open .*surface|public .*rawValue|open .*rawValue" /Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal
```

Expected on current pin: exit code `1` with no output.

If this prints public access to both `TerminalView.surface` and `TerminalSurface.rawValue`, use the lower-level GhosttyKit implementation shown in Task 4 Step 2. If it does not, complete Task 2 first.

## Task 2: Fallback Ghostty SPM Predicate Exposure

**Files:**
- Modify: `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal/Surface/TerminalSurface.swift`
- Modify: `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal/Platform/AppKit/AppTerminalView.swift`

- [ ] **Step 1: Add a public predicate to `TerminalSurface`**

In `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal/Surface/TerminalSurface.swift`, insert this in `TerminalSurface` near the existing state queries:

```swift
    public var needsConfirmQuit: Bool {
        guard let surface else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }
```

- [ ] **Step 2: Add an AppKit view-level predicate**

In `/Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm/Sources/GhosttyTerminal/Platform/AppKit/AppTerminalView.swift`, insert this in `AppTerminalView` after `setSurfaceVisible(_:)`:

```swift
        open var needsConfirmQuit: Bool {
            surface?.needsConfirmQuit ?? false
        }
```

- [ ] **Step 3: Verify the dependency wrapper builds**

Run:

```bash
cd /Users/asyl/Library/Developer/Xcode/DerivedData/Ibudo-dqpysrwrwmehvtbojqgdxfutlyha/SourcePackages/checkouts/libghostty-spm
swift test
```

Expected: PASS for the package tests that run on the host. If the package cannot run all tests because the binary artifact is unavailable in the checkout, run Task 6's Ibudo build after applying Task 4; that build is the acceptance gate for Ibudo integration.

- [ ] **Step 4: Make the dependency change durable**

Do not rely on a DerivedData-only edit for final Ibudo work. Put the two wrapper changes into the source that Ibudo will resolve at build time: an upstream `libghostty-spm` release, a forked package revision, or an Xcode SwiftPM local package override. If using a forked or released revision, update `/Users/asyl/Documents/ibudo/Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` so it points at that revision.

## Task 3: Predicate-Driven Adapter Tests

**Files:**
- Modify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift:39-67`

- [ ] **Step 1: Replace the blanket-confirmation test**

Replace `testGhosttySPMAdapterRequiresConfirmationBeforeClosingRunningShell` with these two tests:

```swift
  func testGhosttySPMAdapterRequiresConfirmationWhenGhosttyPredicateRequiresIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(closeConfirmationPredicate: { paneID, _ in
      predicateRequests.append(paneID)
      return true
    })
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    switch adapter.close(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      XCTAssertEqual(prompt.id, "terminal-close-pane-ghostty")
      XCTAssertEqual(prompt.title, "Close Terminal?")
    default:
      XCTFail("Expected close confirmation when Ghostty predicate requires it")
    }
    XCTAssertEqual(predicateRequests, [paneID])
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .running)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty")),
      .closed(paneID)
    )
    XCTAssertEqual(predicateRequests, [paneID, paneID])
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  }

  func testGhosttySPMAdapterClosesRunningShellWithoutConfirmationWhenGhosttyPredicateAllowsIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(closeConfirmationPredicate: { paneID, _ in
      predicateRequests.append(paneID)
      return false
    })
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(adapter.close(paneID, reason: .userRequested), .closed(paneID))
    XCTAssertEqual(predicateRequests, [paneID])
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  }
```

- [ ] **Step 2: Run the new failing test**

Run:

```bash
xcodebuild test -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterClosesRunningShellWithoutConfirmationWhenGhosttyPredicateAllowsIt
```

Expected before Task 4: FAIL at compile time with `extra argument 'closeConfirmationPredicate' in call`.

## Task 4: Predicate-Driven Adapter Implementation

**Files:**
- Modify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:13-23`
- Modify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:110-137`

- [ ] **Step 1: Add the predicate seam**

In `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`, add the stored predicate after `lifecycleHandler`, and replace `public init() {}` with these initializers:

```swift
  private let closeConfirmationPredicate: @MainActor (PaneContentID, TerminalView) -> Bool

  public init() {
    closeConfirmationPredicate = Self.ghosttyNeedsCloseConfirmation
  }

  init(
    closeConfirmationPredicate: @escaping @MainActor (PaneContentID, TerminalView) -> Bool
  ) {
    self.closeConfirmationPredicate = closeConfirmationPredicate
  }
```

- [ ] **Step 2: Add the real Ghostty predicate implementation**

If Task 1 found a public high-level predicate or Task 2 exposed `AppTerminalView.needsConfirmQuit`, add this private method before `closeConfirmationPrompt(for:)`:

```swift
  private static func ghosttyNeedsCloseConfirmation(
    paneContentID _: PaneContentID,
    view: TerminalView
  ) -> Bool {
    view.needsConfirmQuit
  }
```

If Task 1 found public lower-level access but no high-level predicate, add `import GhosttyKit` near the top of the file and use this method instead:

```swift
  private static func ghosttyNeedsCloseConfirmation(
    paneContentID _: PaneContentID,
    view: TerminalView
  ) -> Bool {
    guard let surface = view.surface?.rawValue else { return false }
    return ghostty_surface_needs_confirm_quit(surface)
  }
```

If neither version compiles, Task 2 has not been completed against the dependency source used by the Ibudo build.

- [ ] **Step 3: Replace the blanket running-state confirmation gate**

Replace `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:122-131` with:

```swift
    let requiresConfirmation =
      handle.state == .running && closeConfirmationPredicate(paneContentID, handle.view)
    if requiresConfirmation {
      let prompt = Self.closeConfirmationPrompt(for: paneContentID)
      switch reason {
      case .userRequested:
        return .requiresConfirmation(prompt)
      case .userConfirmed(let confirmationID) where confirmationID != prompt.id:
        return .requiresConfirmation(prompt)
      case .userConfirmed, .paneDestroyed, .runtimeFailed:
        break
      }
    }
```

Keep the existing close transition immediately below it:

```swift
    handle.stateBeforeClose = handle.state
    handle.state = .closing
    handle.view.setSurfaceVisible(false)
    return .closed(paneContentID)
```

- [ ] **Step 4: Run the adapter tests**

Run:

```bash
xcodebuild test -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests
```

Expected after Task 4: PASS. The new false-predicate test confirms a running Ghostty terminal can close without confirmation when Ghostty says confirmation is not needed. The true-predicate test confirms the existing prompt and confirmed retry still work.

## Task 5: Routing Regression Verification

**Files:**
- Verify: `/Users/asyl/Documents/ibudo/Ibudo/PaneActionRuntimeDispatch.swift`
- Verify: `/Users/asyl/Documents/ibudo/Ibudo/TerminalExitRouter.swift`
- Verify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`

- [ ] **Step 1: Run close policy routing tests unchanged**

Run:

```bash
xcodebuild test -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests
```

Expected: PASS. This confirms:

- `.requiresConfirmation` still prevents pane removal and terminal destruction.
- Confirmed retry still reaches close and destroys the terminal handle once.
- Mismatched confirmation IDs still do not close the terminal pane.
- Shell exit still bypasses confirmation and closes or replaces panes through `TerminalExitRouter`.

- [ ] **Step 2: Run focused adapter and routing tests together**

Run:

```bash
xcodebuild test -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests
```

Expected: PASS.

## Task 6: Final Non-Visual Verification

**Files:**
- Verify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Verify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Verify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`

- [ ] **Step 1: Build the app target**

Run:

```bash
xcodebuild build -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -enableCodeCoverage NO
```

Expected: PASS.

- [ ] **Step 2: Run the full test target only if focused tests passed**

Run:

```bash
xcodebuild test -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -enableCodeCoverage NO
```

Expected: PASS. This command is allowed to take at least 2 minutes.

- [ ] **Step 3: Confirm the implementation stayed scoped**

Run:

```bash
git diff -- /Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift /Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift /Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift /Users/asyl/Documents/ibudo/Ibudo/PaneActionRuntimeDispatch.swift /Users/asyl/Documents/ibudo/Ibudo/TerminalExitRouter.swift
```

Expected: diff only in:

- `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`

Expected no diff in:

- `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- `/Users/asyl/Documents/ibudo/Ibudo/PaneActionRuntimeDispatch.swift`
- `/Users/asyl/Documents/ibudo/Ibudo/TerminalExitRouter.swift`

No visual testing, screenshots, or manual UI validation are part of this plan.

## Acceptance Criteria

- `GhosttyTerminalRuntimeAdapter.close(_:reason:)` no longer prompts solely because `handle.state == .running`.
- A running Ghostty terminal returns `.requiresConfirmation` only when Ghostty's predicate returns `true` for the pane's current surface.
- A running Ghostty terminal closes immediately when Ghostty's predicate returns `false`.
- Existing confirmed retry, mismatched confirmation, close cancellation, and shell-exit behavior remains unchanged.
- All verification commands in Tasks 4-6 pass.

## Self-Review

- Spec coverage: The plan covers the adapter blanket-confirmation replacement, routing preservation, focused tests, fallback for missing `GhosttyTerminal` API, and non-visual verification.
- Red-flag scan: The plan contains no incomplete steps and no commit instructions.
- Type consistency: The predicate seam consistently uses `@MainActor (PaneContentID, TerminalView) -> Bool`; the production method and tests match that signature.
