# Terminal Per-Surface Environment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace Ibudo's process-global Ghostty launch environment mutation with per-terminal Ghostty configuration.

**Architecture:** Build a sanitized launch environment once per `LocalTerminalLaunchRequest`, pass it into the per-pane `TerminalViewState`/`TerminalController` as Ghostty `env = KEY=VALUE` config lines, and keep cwd in `TerminalSurfaceOptions`. Remove `TerminalLaunchEnvironmentScope`, `setenv`, and `unsetenv` from the adapter.

**Tech Stack:** Swift, AppKit, XCTest, `GhosttyTerminal`, Ghostty config `env`, `xcodebuild`.

---

## Evidence

- Current mutation is in `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`: `TerminalLaunchEnvironmentScope.perform`, `setenv`, and `unsetenv`.
- Launch env is built in `/Users/asyl/Documents/ibudo/Ibudo/TerminalRuntimeBootstrap.swift` via `terminalEnvironment(for:in:)`.
- Current `libghostty-spm` pin is `1.2.3` at `df168f41e5a22b319c184e40f021895746ad4e8f`.
- Current `GhosttyTerminal.TerminalSurfaceOptions` has no environment property, but `TerminalViewState` creates one `TerminalController` per pane and `TerminalConfiguration.Builder.withCustom("env", "KEY=VALUE")` renders Ghostty config lines.
- Ghostty source documents `env = KEY=VALUE` for terminal surface command environments since Ghostty 1.2.0.
- cmux, macterm, and muxy prove the lower-level raw path with `ghostty_surface_config_s.env_vars` if the config route does not satisfy runtime acceptance.

## File Map

- Modify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  - Owns Ghostty adapter, per-pane host view, launch config assembly, lifecycle callbacks, and debug snapshot.
- Modify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
  - Adds launch environment config rendering and sanitization tests.
- Modify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
  - Adds a source-level regression guard against process-global env mutation in the Ghostty adapter.

No production or test files outside this list are part of this plan.

## Task 1: Add Failing Regression Tests

**Files:**
- Modify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Modify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`

- [ ] **Step 1: Add Ghostty launch environment config tests**

In `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`, add these tests inside `GhosttyTerminalRuntimeSPMTests`:

```swift
  func testGhosttyLaunchEnvironmentRendersDeterministicGhosttyEnvConfig() {
    let rendered = GhosttyLaunchEnvironment.renderedConfiguration(
      for: [
        "IBUDO_PANE_ID": "pane-1",
        "CUSTOM_FLAG": "1",
      ]
    )

    XCTAssertEqual(
      rendered.split(separator: "\n").map(String.init),
      [
        "env = CUSTOM_FLAG=1",
        "env = IBUDO_PANE_ID=pane-1",
      ]
    )
  }

  func testGhosttyLaunchEnvironmentDropsEntriesThatCannotBeRenderedAsGhosttyEnvConfig() {
    let nul = String(UnicodeScalar(0)!)

    let environment = [
      "GOOD": "ok",
      "EQUALS_IN_VALUE": "a=b",
      "": "empty-key",
      "BAD=KEY": "bad-key",
      "NUL\(nul)KEY": "bad-key",
      "EMPTY_VALUE": "",
      "NUL_VALUE": "a\(nul)b",
      "NEWLINE_VALUE": "a\nb",
      "RETURN_VALUE": "a\rb",
    ]

    XCTAssertEqual(
      GhosttyLaunchEnvironment.sanitized(environment),
      [
        "GOOD": "ok",
        "EQUALS_IN_VALUE": "a=b",
      ]
    )
    XCTAssertEqual(
      GhosttyLaunchEnvironment.renderedConfiguration(for: environment)
        .split(separator: "\n")
        .map(String.init),
      [
        "env = EQUALS_IN_VALUE=a=b",
        "env = GOOD=ok",
      ]
    )
  }

  func testGhosttySPMAdapterStoresSanitizedLaunchEnvironmentInSnapshot() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")
    let nul = String(UnicodeScalar(0)!)

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: [
          "GOOD": "ok",
          "EQUALS_IN_VALUE": "a=b",
          "": "empty-key",
          "BAD=KEY": "bad-key",
          "NUL\(nul)KEY": "bad-key",
          "EMPTY_VALUE": "",
          "NUL_VALUE": "a\(nul)b",
          "NEWLINE_VALUE": "a\nb",
          "RETURN_VALUE": "a\rb",
        ]
      )
    )

    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      [
        "EQUALS_IN_VALUE",
        "GOOD",
      ]
    )
  }
```

- [ ] **Step 2: Add process-global mutation source guard**

In `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`, add this test before `private func launchRequest(...)`:

```swift
  func testGhosttyAdapterDoesNotUseProcessGlobalEnvironmentMutation() throws {
    let root = try repositoryRoot()
    let adapterPath = root.appendingPathComponent(
      "IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift"
    )
    let contents = try String(contentsOf: adapterPath, encoding: .utf8)

    let bannedPatterns = [
      "TerminalLaunchEnvironmentScope",
      "setenv(",
      "unsetenv(",
    ]

    XCTAssertEqual(
      bannedPatterns.filter { contents.contains($0) },
      []
    )
  }
```

- [ ] **Step 3: Run the new tests and confirm failure**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-env-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttyLaunchEnvironmentRendersDeterministicGhosttyEnvConfig -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttyLaunchEnvironmentDropsEntriesThatCannotBeRenderedAsGhosttyEnvConfig -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterStoresSanitizedLaunchEnvironmentInSnapshot -only-testing:IbudoTests/TerminalRuntimeRegistryTests/testGhosttyAdapterDoesNotUseProcessGlobalEnvironmentMutation
```

Expected: FAIL. Before implementation, `GhosttyLaunchEnvironment` is undefined and the adapter still contains `TerminalLaunchEnvironmentScope`, `setenv(`, and `unsetenv(`.

## Task 2: Add Ghostty Launch Environment Assembly

**Files:**
- Modify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Test: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`

- [ ] **Step 1: Add an internal helper in the adapter file**

In `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`, add this file-scope helper before `GhosttyTerminalRuntimeAdapter`:

```swift
enum GhosttyLaunchEnvironment {
  static func sanitized(_ environment: [String: String]) -> [String: String] {
    environment.reduce(into: [String: String]()) { result, pair in
      guard canRenderKey(pair.key), canRenderValue(pair.value) else {
        return
      }
      result[pair.key] = pair.value
    }
  }

  static func terminalConfiguration(for environment: [String: String]) -> TerminalConfiguration {
    let pairs = sanitized(environment).sorted { lhs, rhs in
      lhs.key < rhs.key
    }

    return TerminalConfiguration { builder in
      for pair in pairs {
        builder.withCustom("env", "\(pair.key)=\(pair.value)")
      }
    }
  }

  static func renderedConfiguration(for environment: [String: String]) -> String {
    terminalConfiguration(for: environment).rendered
  }

  private static func canRenderKey(_ key: String) -> Bool {
    !key.isEmpty && !key.contains("=") && !containsConfigTerminator(key)
  }

  private static func canRenderValue(_ value: String) -> Bool {
    !value.isEmpty && !containsConfigTerminator(value)
  }

  private static func containsConfigTerminator(_ value: String) -> Bool {
    value.unicodeScalars.contains { scalar in
      scalar.value == 0 || scalar.value == 10 || scalar.value == 13
    }
  }
}
```

The helper is internal so `@testable import IbudoTerminalRuntime` can test the rendered Ghostty config without importing `GhosttyTerminal` in the app-level tests.

- [ ] **Step 2: Run helper tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-env-helper CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttyLaunchEnvironmentRendersDeterministicGhosttyEnvConfig -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttyLaunchEnvironmentDropsEntriesThatCannotBeRenderedAsGhosttyEnvConfig
```

Expected: PASS for the two helper tests. `testGhosttySPMAdapterStoresSanitizedLaunchEnvironmentInSnapshot` still fails until Task 3 passes the sanitized environment into the handle.

## Task 3: Wire Per-Pane Ghostty Config And Remove Process Mutation

**Files:**
- Modify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Test: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Test: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`

- [ ] **Step 1: Build sanitized launch env before creating Ghostty state**

In `GhosttyTerminalRuntimeAdapter.prepare(_:)`, replace the initial `options` and `viewState` setup with:

```swift
    let launchEnvironment = GhosttyLaunchEnvironment.sanitized(request.environment)
    let options = TerminalSurfaceOptions(
      backend: .exec,
      workingDirectory: request.requestedCWD,
      context: .split
    )
    let viewState = TerminalViewState(
      terminalConfiguration: GhosttyLaunchEnvironment.terminalConfiguration(
        for: launchEnvironment
      )
    )
    viewState.configuration = options
```

- [ ] **Step 2: Stop passing launch env into the NSView**

In the same method, replace the `IbudoGhosttyTerminalView` initializer call with:

```swift
    let terminalView = IbudoGhosttyTerminalView(
      frame: .zero,
      paneContentID: request.paneContentID,
      adapter: self
    )
```

In the `GhosttyTerminalHandle` initializer call, pass the sanitized env:

```swift
      environment: launchEnvironment,
```

- [ ] **Step 3: Replace `IbudoGhosttyTerminalView`**

Replace the whole `IbudoGhosttyTerminalView` class with:

```swift
@MainActor
private final class IbudoGhosttyTerminalView: TerminalView {
  private let paneContentID: PaneContentID
  private weak var adapter: GhosttyTerminalRuntimeAdapter?

  init(
    frame: NSRect,
    paneContentID: PaneContentID,
    adapter: GhosttyTerminalRuntimeAdapter
  ) {
    self.paneContentID = paneContentID
    self.adapter = adapter
    super.init(frame: frame)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidMoveToWindow() {
    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    retrySurfaceCreationIfReady()
  }

  override func layout() {
    super.layout()
    retrySurfaceCreationIfReady()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    retrySurfaceCreationIfReady()
  }

  private func performSurfaceCreationOperation(_ operation: () -> Void) {
    operation()
    adapter?.surfaceCreationAttemptFinished(for: paneContentID)
  }

  private func retrySurfaceCreationIfReady() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }
}
```

- [ ] **Step 4: Remove process-global scope and unused import**

Delete the whole `TerminalLaunchEnvironmentScope` enum from `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`.

Remove:

```swift
import Darwin
```

- [ ] **Step 5: Run the regression tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-env-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests -only-testing:IbudoTests/TerminalRuntimeRegistryTests/testGhosttyAdapterDoesNotUseProcessGlobalEnvironmentMutation
```

Expected: PASS. The adapter keeps requested cwd, keeps sanitized launch env keys in the debug snapshot, renders Ghostty env config deterministically, and no longer contains process-global mutation APIs.

## Task 4: Non-Visual Verification

**Files:**
- Verify: `/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Verify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Verify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
- Verify: `/Users/asyl/Documents/ibudo/IbudoTests/TerminalRuntimeBootstrapTests.swift`

- [ ] **Step 1: Confirm process-global APIs are absent**

Run:

```bash
rg -n "TerminalLaunchEnvironmentScope|setenv\\(|unsetenv\\(" IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift
```

Expected: no matches.

- [ ] **Step 2: Run focused terminal runtime tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-env-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests -only-testing:IbudoTests/TerminalRuntimeRegistryTests -only-testing:IbudoTests/TerminalRuntimeBootstrapTests
```

Expected: PASS. This covers Ghostty adapter launch context, the source guard, registry behavior, and bootstrap env construction.

- [ ] **Step 3: Build the app target**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-env-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 4: Check diff hygiene**

Run:

```bash
git diff --check
```

Expected: no whitespace errors.

## Fallback Decision Points

Use the config-based path above first because it is exposed by current `libghostty-spm` and keeps the existing `GhosttyTerminal.TerminalView` lifecycle. It is valid for Ibudo's current injected identity keys because they are non-empty single-line values.

If non-visual runtime evidence later proves `env = KEY=VALUE` is not applied to the spawned shell for this wrapper path, do not reintroduce `setenv` or `unsetenv`. Move to one of these explicit paths:

1. Prefer a `libghostty-spm` API that exposes per-surface env directly on `TerminalSurfaceOptions` or a public surface-config hook. The package implementation should assign `ghostty_surface_config_s.env_vars` and `env_var_count` before `ghostty_surface_new`, matching the cmux/macterm/muxy evidence.
2. If `GhosttyTerminal` still exposes no public hook, treat raw `GhosttyKit` as a separate adapter replacement. Current package internals make this larger than this narrow change: `AppTerminalView.core`, `TerminalController.app`, and `TerminalController.createSurface(...)` are not public, so Ibudo cannot set `env_vars` while continuing to use `TerminalView`.

No VCS actions or user-observed UI checks are included in this plan.

## Completion Criteria

- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift` has no `TerminalLaunchEnvironmentScope`, `setenv(`, or `unsetenv(`.
- Ghostty env config rendering is covered by deterministic tests.
- Bootstrap still produces `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, and `IBUDO_PANE_INDEX`.
- Focused `xcodebuild test` commands above pass with `-enableCodeCoverage NO`.
