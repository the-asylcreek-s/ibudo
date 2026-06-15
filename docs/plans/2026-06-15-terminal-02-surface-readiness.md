# Terminal Surface Readiness Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Ibudo's Ghostty surface readiness and resize path retry pending creation and defer resize work before reporting terminal surface creation failure.

**Architecture:** Keep the behavior inside `IbudoTerminalRuntime` by adding a small readiness tracker to `GhosttyTerminalRuntimeAdapter.swift`, then have `IbudoGhosttyTerminalView` schedule retries and deferred fit/resize work through the adapter. `TerminalRuntimeBootstrap` remains the host-size router; it should not gain Ghostty-specific readiness logic.

**Tech Stack:** Swift, AppKit, GhosttyTerminal, XCTest, xcodebuild.

---

## Scope

This is terminal.02 surface readiness only.

Do not add a hidden-window offscreen incubator, do not rewrite the terminal portal/registry stack, and do not add screenshot or manual UI validation. The user will handle visual validation.

Every `xcodebuild test` command in this plan includes `-enableCodeCoverage NO`.

## File Map

- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  - Add a readiness tracker for retry budget and latest non-zero resize.
  - Replace immediate retry/failure with scheduled retry and deferred fit/resize.
  - Keep failure reporting through `recordSurfaceCreationFailure`.
- Modify: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
  - Add pure readiness tracker tests.
  - Add adapter-level resize bookkeeping coverage without opening a window.
- Verify: `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
  - Existing lifecycle tests should continue to report `surface_pending`, `surface_created`, and `surface_failed`.
- Verify: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
  - Existing host resize routing tests should continue to pass without Ghostty-specific changes.
- Do not modify: `Ibudo/TerminalRuntimeBootstrap.swift`
  - Only change this if a focused test exposes a host routing regression directly caused by the runtime change.

## Behavioral Target

- `viewDidMoveToWindow` may still attempt surface creation immediately.
- If the attempt returns while the handle is still `.pendingSurface`, attached, and non-zero-sized, do not fail on the first attempt.
- Retry surface creation on the main queue with a bounded retry budget.
- `setFrameSize`, `layout`, `viewDidChangeBackingProperties`, and adapter `resize(_:to:scale:)` should coalesce a deferred `fitToSize()` pass, then retry surface creation if the view is now attached and sized.
- Only mark `.terminalSurfaceCreationFailed` after the retry budget is exhausted while the handle is still pending, attached, and sized.
- If the view is detached or zero-sized, stay pending and wait for the next host/window/size event.

### Task 1: Add Readiness Tracker Tests

**Files:**
- Modify: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`

- [ ] **Step 1: Add pure readiness tests**

Add these tests inside `GhosttyTerminalRuntimeSPMTests`:

```swift
  func testGhosttySurfaceReadinessRetriesBeforeFailing() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForWindow),
      .waitForWindow
    )
    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForSize),
      .waitForSize
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 0)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 1)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 2)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .fail(.terminalSurfaceCreationFailed)
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 3)
  }

  func testGhosttySurfaceReadinessStoresLatestRenderableResize() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 0, height: 200), scale: 2),
      .waitForSize
    )
    XCTAssertNil(readiness.pendingResize)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 400, height: 300), scale: 2),
      .scheduleDeferredResize
    )
    XCTAssertEqual(
      readiness.pendingResize,
      GhosttyPendingSurfaceResize(size: CGSize(width: 400, height: 300), scale: 2)
    )

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 640, height: 480), scale: 1),
      .scheduleDeferredResize
    )
    XCTAssertEqual(
      readiness.pendingResize,
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

  func testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 1)

    readiness.recordSurfaceAttached()

    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 0)
    XCTAssertNil(readiness.pendingResize)
  }
```

- [ ] **Step 2: Run the new tests and confirm they fail before implementation**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySurfaceReadinessRetriesBeforeFailing -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySurfaceReadinessStoresLatestRenderableResize -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach
```

Expected: FAIL to compile with missing `GhosttySurfaceReadinessState`, `GhosttySurfaceReadinessDecision`, and `GhosttyPendingSurfaceResize`.

### Task 2: Add Adapter-Level Pending Resize Coverage

**Files:**
- Modify: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`

- [ ] **Step 1: Add the adapter test**

Add this test inside `GhosttyTerminalRuntimeSPMTests`:

```swift
  func testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.resize(paneID, to: CGSize(width: 320, height: 200), scale: 2)
    adapter.resize(paneID, to: CGSize(width: 640, height: 480), scale: 1)

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .pendingSurface)
    XCTAssertNil(adapter.debugSnapshot(for: paneID)?.failureCode)
    XCTAssertEqual(
      adapter.debugPendingSurfaceResize(for: paneID),
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }
```

- [ ] **Step 2: Run the adapter test and confirm it fails before implementation**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-adapter-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface
```

Expected: FAIL to compile with missing `debugPendingSurfaceResize(for:)` and `GhosttyPendingSurfaceResize`.

### Task 3: Implement Readiness State and Adapter Bookkeeping

**Files:**
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`

- [ ] **Step 1: Add readiness support types**

Add these types near the top of `GhosttyTerminalRuntimeAdapter.swift`, after the imports:

```swift
internal struct GhosttyPendingSurfaceResize: Equatable {
  var size: CGSize
  var scale: CGFloat
}

internal enum GhosttySurfaceReadiness: Equatable {
  case waitingForWindow
  case waitingForSize
  case ready
}

internal enum GhosttySurfaceReadinessDecision: Equatable {
  case waitForWindow
  case waitForSize
  case scheduleSurfaceRetry
  case scheduleDeferredResize
  case fail(TerminalRuntimeFailureCode)
}

internal struct GhosttySurfaceReadinessPolicy {
  var maxSurfaceCreationAttempts: Int
  var retryDelay: DispatchTimeInterval
  var deferredResizeDelay: DispatchTimeInterval

  static let production = GhosttySurfaceReadinessPolicy(
    maxSurfaceCreationAttempts: 3,
    retryDelay: .milliseconds(50),
    deferredResizeDelay: .milliseconds(100)
  )
}

internal struct GhosttySurfaceReadinessState: Equatable {
  private let maxSurfaceCreationAttempts: Int
  private(set) var surfaceCreationAttemptCount = 0
  private(set) var pendingResize: GhosttyPendingSurfaceResize?

  init(maxSurfaceCreationAttempts: Int) {
    self.maxSurfaceCreationAttempts = max(1, maxSurfaceCreationAttempts)
  }

  mutating func recordResize(
    size: CGSize,
    scale: CGFloat
  ) -> GhosttySurfaceReadinessDecision {
    guard size.width > 0, size.height > 0 else {
      return .waitForSize
    }

    pendingResize = GhosttyPendingSurfaceResize(size: size, scale: scale)
    return .scheduleDeferredResize
  }

  mutating func recordSurfaceCreationAttemptFinished(
    readiness: GhosttySurfaceReadiness
  ) -> GhosttySurfaceReadinessDecision {
    switch readiness {
    case .waitingForWindow:
      return .waitForWindow
    case .waitingForSize:
      return .waitForSize
    case .ready:
      surfaceCreationAttemptCount += 1
      guard surfaceCreationAttemptCount >= maxSurfaceCreationAttempts else {
        return .scheduleSurfaceRetry
      }
      return .fail(.terminalSurfaceCreationFailed)
    }
  }

  mutating func recordSurfaceAttached() {
    surfaceCreationAttemptCount = 0
    pendingResize = nil
  }

  mutating func recordSurfaceDetached() {
    surfaceCreationAttemptCount = 0
  }
}
```

- [ ] **Step 2: Add adapter policy storage and test initializer**

Replace the current initializer area:

```swift
  private var handles: [PaneContentID: GhosttyTerminalHandle] = [:]
  private var retiredHosts: [PaneContentID: NSView] = [:]
  private var failedHosts: [PaneContentID: NSView] = [:]

  public init() {}
```

with:

```swift
  private let surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy
  private var handles: [PaneContentID: GhosttyTerminalHandle] = [:]
  private var retiredHosts: [PaneContentID: NSView] = [:]
  private var failedHosts: [PaneContentID: NSView] = [:]

  public init() {
    self.surfaceReadinessPolicy = .production
  }

  internal init(surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy) {
    self.surfaceReadinessPolicy = surfaceReadinessPolicy
  }
```

- [ ] **Step 3: Pass readiness state into each handle**

In `prepare(_:)`, replace the `GhosttyTerminalHandle` construction with:

```swift
    let handle = GhosttyTerminalHandle(
      paneContentID: request.paneContentID,
      requestedCWD: request.requestedCWD,
      environment: request.environment,
      view: terminalView,
      viewState: viewState,
      surfaceReadiness: GhosttySurfaceReadinessState(
        maxSurfaceCreationAttempts: surfaceReadinessPolicy.maxSurfaceCreationAttempts
      )
    )
```

- [ ] **Step 4: Update `GhosttyTerminalHandle` storage**

In `GhosttyTerminalHandle`, add these stored properties after `failureCode`:

```swift
  var surfaceReadiness: GhosttySurfaceReadinessState
  var surfaceCreationRetryWorkItem: DispatchWorkItem?
  var deferredResizeWorkItem: DispatchWorkItem?
```

Update its initializer signature to:

```swift
  init(
    paneContentID: PaneContentID,
    requestedCWD: String,
    environment: [String: String],
    view: TerminalView,
    viewState: TerminalViewState,
    surfaceReadiness: GhosttySurfaceReadinessState
  ) {
    self.paneContentID = paneContentID
    self.requestedCWD = requestedCWD
    self.environment = environment
    self.view = view
    self.viewState = viewState
    self.surfaceReadiness = surfaceReadiness
  }
```

Update `retire()` to cancel pending work before changing the view:

```swift
  func retire() {
    surfaceCreationRetryWorkItem?.cancel()
    surfaceCreationRetryWorkItem = nil
    deferredResizeWorkItem?.cancel()
    deferredResizeWorkItem = nil
    state = .destroyed
    stateBeforeClose = nil
    viewState.onClose = nil
    view.delegate = nil
    view.controller = nil
    view.setSurfaceVisible(false)
    delegate = nil
  }
```

- [ ] **Step 5: Add debug access for the adapter test**

Add this method next to `debugSnapshot(for:)`:

```swift
  internal func debugPendingSurfaceResize(
    for paneContentID: PaneContentID
  ) -> GhosttyPendingSurfaceResize? {
    handles[paneContentID]?.surfaceReadiness.pendingResize
  }
```

- [ ] **Step 6: Run the readiness and adapter tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-state-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySurfaceReadinessRetriesBeforeFailing -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySurfaceReadinessStoresLatestRenderableResize -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface
```

Expected: the pure readiness tests PASS. The adapter pending resize test may still FAIL because `resize(_:to:scale:)` has not recorded pending resize yet.

### Task 4: Route Resize Through Deferred Runtime Work

**Files:**
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`

- [ ] **Step 1: Update adapter resize**

Replace `resize(_:to:scale:)` with:

```swift
  public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    _ = handle.surfaceReadiness.recordResize(size: size, scale: scale)
    handle.view.setFrameSize(size)
    handle.view.fitToSize()
    scheduleDeferredResize(for: paneContentID)
    scheduleSurfaceCreationRetryIfReady(for: paneContentID)
  }
```

- [ ] **Step 2: Add scheduling helpers**

Add these methods near `surfaceCreationAttemptFinished(for:)`:

```swift
  fileprivate func scheduleSurfaceCreationRetryIfReady(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID],
      handle.isLive,
      surfaceReadiness(for: handle) == .ready,
      handle.surfaceCreationRetryWorkItem == nil
    else {
      return
    }

    let workItem = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.runScheduledSurfaceCreationRetry(for: paneContentID)
      }
    }
    handle.surfaceCreationRetryWorkItem = workItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + surfaceReadinessPolicy.retryDelay,
      execute: workItem
    )
  }

  fileprivate func scheduleDeferredResize(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    handle.deferredResizeWorkItem?.cancel()

    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        self?.applyDeferredResize(for: paneContentID, clearsScheduledWork: false)
      }
    }

    let workItem = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.applyDeferredResize(for: paneContentID, clearsScheduledWork: true)
      }
    }
    handle.deferredResizeWorkItem = workItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + surfaceReadinessPolicy.deferredResizeDelay,
      execute: workItem
    )
  }

  private func runScheduledSurfaceCreationRetry(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    handle.surfaceCreationRetryWorkItem = nil
    guard surfaceReadiness(for: handle) == .ready else {
      return
    }

    (handle.view as? IbudoGhosttyTerminalView)?.retrySurfaceCreationFromAdapter()
  }

  private func applyDeferredResize(
    for paneContentID: PaneContentID,
    clearsScheduledWork: Bool
  ) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    if clearsScheduledWork {
      handle.deferredResizeWorkItem = nil
    }
    (handle.view as? IbudoGhosttyTerminalView)?.applyDeferredResizeFromAdapter()
  }

  private func surfaceReadiness(for handle: GhosttyTerminalHandle) -> GhosttySurfaceReadiness {
    guard handle.state == .pendingSurface else {
      return .waitingForWindow
    }
    guard handle.view.window != nil else {
      return .waitingForWindow
    }
    guard handle.view.bounds.width > 0, handle.view.bounds.height > 0 else {
      return .waitingForSize
    }
    return .ready
  }
```

- [ ] **Step 3: Run the adapter pending resize test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-adapter-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface
```

Expected: PASS.

### Task 5: Make Surface Failure Bounded Instead of Immediate

**Files:**
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`

- [ ] **Step 1: Replace eager failure after creation attempts**

Replace `surfaceCreationAttemptFinished(for:)` with:

```swift
  fileprivate func surfaceCreationAttemptFinished(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    let decision = handle.surfaceReadiness.recordSurfaceCreationAttemptFinished(
      readiness: surfaceReadiness(for: handle)
    )

    switch decision {
    case .waitForWindow, .waitForSize:
      return
    case .scheduleSurfaceRetry:
      scheduleSurfaceCreationRetryIfReady(for: paneContentID)
    case .scheduleDeferredResize:
      scheduleDeferredResize(for: paneContentID)
    case .fail(let code):
      recordSurfaceCreationFailure(for: paneContentID, code: code)
    }
  }
```

Replace `shouldAttemptSurfaceCreation(for:)` with:

```swift
  fileprivate func shouldAttemptSurfaceCreation(for paneContentID: PaneContentID) -> Bool {
    guard let handle = handles[paneContentID], handle.isLive else {
      return false
    }
    return surfaceReadiness(for: handle) == .ready
  }
```

- [ ] **Step 2: Cancel scheduled work on hard failure**

At the start of `recordSurfaceCreationFailure(for:code:)`, after the guard, add:

```swift
    handle.surfaceCreationRetryWorkItem?.cancel()
    handle.surfaceCreationRetryWorkItem = nil
    handle.deferredResizeWorkItem?.cancel()
    handle.deferredResizeWorkItem = nil
```

The method should still set:

```swift
    handle.state = .failed
    handle.failureCode = code
    failedHosts[paneContentID] = Self.makeFailedHostView(for: paneContentID, code: code)
    lifecycleHandler?(paneContentID, .failed, code)
```

- [ ] **Step 3: Reset readiness on attach and detach**

In `terminalDidAttachSurface(_:)`, insert the readiness reset and deferred resize before the lifecycle callback:

```swift
    handle.surfaceCreationRetryWorkItem?.cancel()
    handle.surfaceCreationRetryWorkItem = nil
    handle.surfaceReadiness.recordSurfaceAttached()
    handle.state = .running
    scheduleDeferredResize(for: paneContentID)
    lifecycleHandler?(paneContentID, .running, nil)
```

In `terminalDidDetachSurface(_:)`, insert:

```swift
    handle.surfaceReadiness.recordSurfaceDetached()
    handle.state = .pendingSurface
    lifecycleHandler?(paneContentID, .pendingSurface, nil)
    scheduleSurfaceCreationRetryIfReady(for: paneContentID)
```

- [ ] **Step 4: Run Ghostty adapter tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-ghostty-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests
```

Expected: PASS. Existing `testGhosttySPMAdapterReportsSurfaceCreationFailure` and `testGhosttySPMAdapterReturnsDiagnosticHostAfterSurfaceFailure` must still pass because explicit `recordSurfaceCreationFailure` remains a hard failure path.

### Task 6: Update View Hooks to Schedule Retry and Deferred Resize

**Files:**
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`

- [ ] **Step 1: Replace eager view retry with scheduled retry**

In `IbudoGhosttyTerminalView`, replace `retrySurfaceCreationIfReady()` with:

```swift
  private func retrySurfaceCreationIfReady() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    adapter?.scheduleSurfaceCreationRetryIfReady(for: paneContentID)
  }
```

- [ ] **Step 2: Add adapter-callable view methods**

Add these methods inside `IbudoGhosttyTerminalView`, near `retrySurfaceCreationIfReady()`:

```swift
  fileprivate func retrySurfaceCreationFromAdapter() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }

  fileprivate func applyDeferredResizeFromAdapter() {
    performWithLaunchEnvironment {
      layoutSubtreeIfNeeded()
      fitToSize()
    }
    retrySurfaceCreationIfReady()
  }
```

- [ ] **Step 3: Schedule deferred resize from size/layout/backing hooks**

Update `setFrameSize(_:)` to:

```swift
  override func setFrameSize(_ newSize: NSSize) {
    performWithLaunchEnvironment {
      super.setFrameSize(newSize)
    }
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }
```

Update `layout()` to:

```swift
  override func layout() {
    performWithLaunchEnvironment {
      super.layout()
    }
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }
```

Update `viewDidChangeBackingProperties()` to:

```swift
  override func viewDidChangeBackingProperties() {
    performWithLaunchEnvironment {
      super.viewDidChangeBackingProperties()
    }
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }
```

- [ ] **Step 4: Run focused runtime tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests -only-testing:IbudoTests/TerminalRuntimeRegistryTests -only-testing:IbudoTests/TerminalRuntimeBootstrapTests
```

Expected: PASS. Registry traces should remain `terminal.lifecycle.surface_pending`, `terminal.lifecycle.surface_created`, and `terminal.lifecycle.surface_failed`; host resize routing should remain covered by `testTerminalHostContainerRoutesResizeThroughRegistry`.

### Task 7: Final Non-Visual Verification

**Files:**
- Verify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Verify: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Verify: `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
- Verify: `IbudoTests/TerminalRuntimeBootstrapTests.swift`

- [ ] **Step 1: Run the full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-surface-readiness-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: PASS.

- [ ] **Step 2: Inspect the diff scope**

Run:

```bash
git diff -- IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift IbudoTests/TerminalRuntimeBootstrapTests.swift
```

Expected: production changes are confined to `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`; tests are confined to `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift` unless a focused failure required a narrow registry/bootstrap assertion update.

- [ ] **Step 3: Confirm no visual validation was added**

Run:

```bash
git diff --name-only | rg 'screenshot|snapshot|visual|playwright|Browser|xcuitest' || true
```

Expected: no output.

## Self-Review Checklist

- Spec coverage: The plan covers retry-before-failure, deferred resize, latest resize tracking, unchanged host routing, registry trace preservation, and terminal.02 scope limits.
- Type consistency: `GhosttySurfaceReadinessState`, `GhosttyPendingSurfaceResize`, `GhosttySurfaceReadinessDecision`, and `GhosttySurfaceReadinessPolicy` are introduced before production code uses them.
- Verification: All test commands are non-visual and include `-enableCodeCoverage NO`.
- Scope control: No commit steps, no offscreen incubator, no portal rewrite, no screenshot assertions.

## Unresolved Assumptions

- `TerminalView.fitToSize()` is the correct public GhosttyTerminal abstraction for replaying a resize after AppKit layout settles.
- Three attached-and-sized attempts are enough to avoid transient AppKit timing while still surfacing real Ghostty creation failures.
