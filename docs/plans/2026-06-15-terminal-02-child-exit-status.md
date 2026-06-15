# Terminal Child Exit Status Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Preserve real Ghostty child/process exit status and runtime metadata when available, and report an explicit unknown exit when Ghostty only says the process is no longer alive.

**Architecture:** Keep pane cleanup behavior in `TerminalExitRouter`, but route a richer exit report alongside the existing status. `GhosttyTerminalRuntimeAdapter` stores child-exit metadata when the wrapper exposes it and emits `unknown` instead of fabricating `.exited(code: 0)` when close metadata is missing. Activity Events record source/runtime metadata so diagnostics stay truthful.

**Tech Stack:** Swift, XCTest, AppKit, `libghostty-spm` (`GhosttyTerminal`), Ibudo terminal runtime contracts, Ibudo Activity Events, `xcodebuild`.

---

## Scope Boundaries

- Do not edit files outside the paths listed in this plan.
- Do not add commit, branch, or PR steps.
- Do not use `terminalDidFinishCommand(exitCode:durationNanos:)` as child-process exit evidence; that callback is command-level telemetry, not proof that the shell process exited.
- Every `xcodebuild test` command in this plan includes `-enableCodeCoverage NO`.
- Preserve current pane close/replacement behavior; only fix status/reporting fidelity.

## Evidence To Preserve

- Current lossy mapping is in `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:223`: `terminalDidClose(_:, processAlive:)` emits `.exited(code: 0)` whenever `processAlive == false`.
- Ghostty core sends real child-exit metadata from `/Users/asyl/Documents/ghostty/src/termio/Exec.zig:272-294`: `exit_code` and `runtime_ms`.
- Ghostty surface state records child exit in `/Users/asyl/Documents/ghostty/src/Surface.zig:1225-1235` and uses the exit code for abnormal-exit handling.
- Ghostty macOS has a `childExitedMessage` source in `/Users/asyl/Documents/ghostty/macos/Sources/Ghostty/Surface View/OSSurfaceView.swift:55-56`, but Ibudo's current delegate only receives `terminalDidClose(processAlive:)` and `terminalDidFinishCommand(exitCode:durationNanos:)`.

## File Map

Modify:

- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/TerminalExitRouter.swift`
- `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
- `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`

No new source files are required.

## Task 1: Add Failing Exit Report And Activity Metadata Tests

**Files:**

- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`

- [ ] **Step 1: Add report-based close policy tests**

Add these tests to `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift` after `testShellExitBypassesConfirmationAndClosesNonLastPane`:

```swift
func testShellExitWithRealChildExitReportRecordsExitSourceAndRuntime() throws {
  let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
  let runtime = try Self.runtime(adapter: adapter)
  let surface = try Self.selectedSurface(runtime)
  XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

  runtime.terminalProcessDidExit(
    "pane-1",
    report: TerminalProcessExitReport(
      status: .exited(code: 42),
      runtimeDurationNanos: 1_250_000_000,
      source: .ghosttyChildExited
    )
  )

  XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
  XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
  XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])

  let event = try Self.terminalEvent(
    "terminal.process_exit.closed_pane",
    in: runtime.activityEventStore
  )
  XCTAssertEqual(event.metadata["exit_kind"], .string("exited"))
  XCTAssertEqual(event.metadata["exit_code"], .number(42))
  XCTAssertEqual(event.metadata["exit_status_source"], .string("ghostty.child_exited"))
  XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(1250))
}

func testShellExitWithUnknownStatusRecordsDiagnosticMetadata() throws {
  let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
  let runtime = try Self.runtime(adapter: adapter)
  let surface = try Self.selectedSurface(runtime)
  XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

  runtime.terminalProcessDidExit(
    "pane-1",
    report: .unknown(source: .ghosttyCloseWithoutExitMetadata)
  )

  XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
  XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
  XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])

  let event = try Self.terminalEvent(
    "terminal.process_exit.closed_pane",
    in: runtime.activityEventStore
  )
  XCTAssertEqual(event.metadata["exit_kind"], .string("unknown"))
  XCTAssertEqual(
    event.metadata["exit_status_source"],
    .string("ghostty.close_without_exit_metadata")
  )
  XCTAssertNil(event.metadata["exit_code"])
  XCTAssertNil(event.metadata["exit_signal"])
  XCTAssertNil(event.metadata["exit_runtime_ms"])
}
```

- [ ] **Step 2: Update the close-policy fake adapter to accept reports**

In `RecordingClosePolicyTerminalRuntimeAdapter`, change the handler type and add a report emitter while preserving the existing status helper:

```swift
var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?

func emitProcessExit(_ paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
  processExitHandler?(paneContentID, .statusOnly(status))
}

func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
  processExitHandler?(paneContentID, report)
}
```

- [ ] **Step 3: Update registry test fakes for the new handler signature**

In `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`, update any fake adapter that conforms to `TerminalProcessExitReportingAdapter` to use:

```swift
var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
```

When a test emits a plain status, wrap it explicitly:

```swift
processExitHandler?(paneContentID, .statusOnly(.exited(code: 0)))
```

- [ ] **Step 4: Run the new tests and confirm they fail for missing API**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-child-exit-report-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests/testShellExitWithRealChildExitReportRecordsExitSourceAndRuntime -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests/testShellExitWithUnknownStatusRecordsDiagnosticMetadata
```

Expected: FAIL at compile time because `TerminalProcessExitReport`, `TerminalProcessExitReportSource`, `TerminalProcessExitStatus.unknown`, and `terminalProcessDidExit(_:report:)` do not exist yet.

## Task 2: Add Exit Report Contracts And Route Them Through Activity Recording

**Files:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalExitRouter.swift`

- [ ] **Step 1: Extend terminal runtime contracts**

In `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`, replace the current `TerminalProcessExitStatus` block with:

```swift
public enum TerminalProcessExitStatus: Equatable, Sendable {
  case exited(code: Int32)
  case signaled(signal: Int32)
  case unknown
}

public enum TerminalProcessExitReportSource: String, Equatable, Sendable {
  case runtimeStatusOnly = "runtime.status_only"
  case ghosttyChildExited = "ghostty.child_exited"
  case ghosttyCloseWithoutExitMetadata = "ghostty.close_without_exit_metadata"
}

public struct TerminalProcessExitReport: Equatable, Sendable {
  public var status: TerminalProcessExitStatus
  public var runtimeDurationNanos: UInt64?
  public var source: TerminalProcessExitReportSource

  public init(
    status: TerminalProcessExitStatus,
    runtimeDurationNanos: UInt64? = nil,
    source: TerminalProcessExitReportSource
  ) {
    self.status = status
    self.runtimeDurationNanos = runtimeDurationNanos
    self.source = source
  }

  public static func statusOnly(_ status: TerminalProcessExitStatus) -> Self {
    Self(status: status, source: .runtimeStatusOnly)
  }

  public static func ghosttyChildExited(code: Int32, runtimeMilliseconds: UInt64) -> Self {
    Self(
      status: .exited(code: code),
      runtimeDurationNanos: runtimeMilliseconds * 1_000_000,
      source: .ghosttyChildExited
    )
  }

  public static func unknown(source: TerminalProcessExitReportSource) -> Self {
    Self(status: .unknown, source: source)
  }
}
```

Then change `TerminalProcessExitReportingAdapter.processExitHandler` to:

```swift
var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)? {
  get set
}
```

- [ ] **Step 2: Keep registry cleanup behavior status-based**

In `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`, update `bindProcessExitHandler` to accept a report but keep cleanup using `report.status`:

```swift
public init(
  adapter: TerminalRuntimeAdapter,
  traceRecorder: TerminalRuntimeTraceRecorder? = nil
) {
  self.adapter = adapter
  self.traceRecorder = traceRecorder
  bindProcessExitHandler { [weak self] paneContentID, report in
    self?.processExited(paneContentID, status: report.status)
  }
  bindLifecycleHandler { [weak self] paneContentID, state, failureCode in
    self?.surfaceLifecycleChanged(
      paneContentID,
      state: state,
      failureCode: failureCode
    )
  }
}

public func bindProcessExitHandler(
  _ handler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
) {
  guard let processExitAdapter = adapter as? TerminalProcessExitReportingAdapter else {
    return
  }
  processExitAdapter.processExitHandler = handler
}
```

Leave `processExited(_:status:)` unchanged except that callers can pass `.unknown`.

- [ ] **Step 3: Add report overloads to runtime launch bootstrap**

In `Ibudo/RuntimeLaunchBootstrap.swift`, replace `terminalProcessDidExit(_:status:)` with both overloads:

```swift
func terminalProcessDidExit(
  _ paneContentID: PaneContentID,
  status: TerminalProcessExitStatus
) {
  terminalProcessDidExit(paneContentID, report: .statusOnly(status))
}

func terminalProcessDidExit(
  _ paneContentID: PaneContentID,
  report: TerminalProcessExitReport
) {
  terminalExitRouter.handleExit(paneContentID: paneContentID, report: report)
}
```

Update the runtime registry binding closure to route the full report:

```swift
terminalRuntimeRegistry.bindProcessExitHandler {
  [weak terminalExitRouter] paneContentID, report in
  terminalExitRouter?.handleExit(paneContentID: paneContentID, report: report)
}
```

- [ ] **Step 4: Route reports through `TerminalExitRouter`**

In `Ibudo/TerminalExitRouter.swift`, replace `handleExit(paneContentID:status:)` with status and report overloads:

```swift
func handleExit(paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
  handleExit(paneContentID: paneContentID, report: .statusOnly(status))
}

func handleExit(paneContentID: PaneContentID, report: TerminalProcessExitReport) {
  guard let exitContext = context(for: paneContentID) else {
    registry.processExited(paneContentID, status: report.status)
    return
  }

  if exitContext.paneCount > 1 {
    closeExitedPane(exitContext, report: report)
    return
  }

  switch lastPaneExitPolicy {
  case .newTerminal:
    replaceExitedPane(exitContext, report: report)
  case .closeWorkspaceTab:
    closeTabOrPreserveWorkspace(exitContext, report: report)
  }
}
```

Then rename private parameters in this file from `status: TerminalProcessExitStatus` / `processStatus: TerminalProcessExitStatus` to `report: TerminalProcessExitReport` / `processReport: TerminalProcessExitReport`. Keep every `registry.processExited(..., status:)` call as `registry.processExited(..., status: report.status)`.

- [ ] **Step 5: Record truthful process metadata**

In `TerminalActivityEventRecorder`, replace `processExitMetadata(_ status: TerminalProcessExitStatus)` with:

```swift
private static func processExitMetadata(
  _ report: TerminalProcessExitReport
) -> [String: ActivityMetadataValue] {
  var metadata: [String: ActivityMetadataValue]
  switch report.status {
  case .exited(let code):
    metadata = [
      "exit_kind": .string("exited"),
      "exit_code": .number(Double(code)),
    ]
  case .signaled(let signal):
    metadata = [
      "exit_kind": .string("signaled"),
      "exit_signal": .number(Double(signal)),
    ]
  case .unknown:
    metadata = [
      "exit_kind": .string("unknown"),
    ]
  }

  metadata["exit_status_source"] = .string(report.source.rawValue)
  if let runtimeDurationNanos = report.runtimeDurationNanos {
    metadata["exit_runtime_ms"] = .number(Double(runtimeDurationNanos) / 1_000_000)
  }
  return metadata
}
```

Update callers in `recordProcessExit(...)` and `recordProcessExitPreservedLastWorkspaceTab(...)` to pass the report.

- [ ] **Step 6: Run focused report tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-child-exit-report-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests/testShellExitWithRealChildExitReportRecordsExitSourceAndRuntime -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests/testShellExitWithUnknownStatusRecordsDiagnosticMetadata
```

Expected: PASS. Existing direct `status:` tests keep passing through `.statusOnly`.

## Task 3: Add Failing Ghostty Adapter Tests For Real And Unknown Exit Reports

**Files:**

- Modify: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`

- [ ] **Step 1: Add Ghostty adapter exit-report tests**

Add these tests before the final closing brace of `GhosttyTerminalRuntimeSPMTests`:

```swift
func testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata() {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-ghostty-exit")
  var reports: [(PaneContentID, TerminalProcessExitReport)] = []
  adapter.processExitHandler = { paneContentID, report in
    reports.append((paneContentID, report))
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp/ghostty-cwd"
    )
  )
  adapter.terminalDidAttachSurface(paneID)

  adapter.terminalDidClose(paneID, processAlive: false)

  XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  XCTAssertEqual(reports.map(\.0), [paneID])
  XCTAssertEqual(
    reports.map(\.1),
    [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
  )
}

func testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose() {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-ghostty-exit")
  var reports: [TerminalProcessExitReport] = []
  adapter.processExitHandler = { _, report in
    reports.append(report)
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp/ghostty-cwd"
    )
  )
  adapter.terminalDidAttachSurface(paneID)
  adapter.terminalDidReceiveChildExit(
    paneID,
    exitCode: 7,
    runtimeMilliseconds: 320
  )

  adapter.terminalDidClose(paneID, processAlive: false)

  XCTAssertEqual(
    reports,
    [
      TerminalProcessExitReport(
        status: .exited(code: 7),
        runtimeDurationNanos: 320_000_000,
        source: .ghosttyChildExited
      )
    ]
  )
}

func testGhosttySPMAdapterEmitsProcessExitOnlyOnce() {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-ghostty-exit")
  var reports: [TerminalProcessExitReport] = []
  adapter.processExitHandler = { _, report in
    reports.append(report)
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp/ghostty-cwd"
    )
  )
  adapter.terminalDidAttachSurface(paneID)

  adapter.terminalDidClose(paneID, processAlive: false)
  adapter.terminalDidClose(paneID, processAlive: false)

  XCTAssertEqual(reports.count, 1)
  XCTAssertEqual(reports.first, .unknown(source: .ghosttyCloseWithoutExitMetadata))
}

func testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive() {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-ghostty-exit")
  var reports: [TerminalProcessExitReport] = []
  adapter.processExitHandler = { _, report in
    reports.append(report)
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp/ghostty-cwd"
    )
  )
  adapter.terminalDidAttachSurface(paneID)

  adapter.terminalDidClose(paneID, processAlive: true)

  XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  XCTAssertEqual(reports, [])
}
```

- [ ] **Step 2: Run adapter tests and confirm current behavior fails**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-child-exit-ghostty-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterEmitsProcessExitOnlyOnce -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive
```

Expected: FAIL because `processExitHandler` still uses `TerminalProcessExitStatus`, `terminalDidReceiveChildExit` does not exist, and `terminalDidClose(processAlive: false)` still fabricates `.exited(code: 0)`.

## Task 4: Implement Ghostty Adapter Exit Report Tracking

**Files:**

- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`

- [ ] **Step 1: Change the adapter handler signature**

At the top of `GhosttyTerminalRuntimeAdapter`, change:

```swift
public var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitStatus) -> Void)?
```

to:

```swift
public var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
```

- [ ] **Step 2: Store exit report state on the Ghostty handle**

Add these properties to `GhosttyTerminalHandle`:

```swift
var childExitReport: TerminalProcessExitReport?
var didEmitProcessExit = false
```

In `retire()`, clear them before dropping the delegate:

```swift
childExitReport = nil
didEmitProcessExit = true
```

- [ ] **Step 3: Add an internal child-exit metadata entry point**

Add this method near `terminalDidClose(_:, processAlive:)`:

```swift
func terminalDidReceiveChildExit(
  _ paneContentID: PaneContentID,
  exitCode: Int32,
  runtimeMilliseconds: UInt64
) {
  guard let handle = handles[paneContentID], handle.isLive else {
    return
  }

  handle.childExitReport = .ghosttyChildExited(
    code: exitCode,
    runtimeMilliseconds: runtimeMilliseconds
  )
}
```

- [ ] **Step 4: Replace fabricated success with truthful report emission**

Replace `terminalDidClose(_:, processAlive:)` with:

```swift
func terminalDidClose(_ paneContentID: PaneContentID, processAlive: Bool) {
  guard let handle = handles[paneContentID], handle.isLive else {
    return
  }

  handle.state = .closing
  guard !processAlive else {
    return
  }
  emitProcessExitIfNeeded(for: handle)
}

private func emitProcessExitIfNeeded(for handle: GhosttyTerminalHandle) {
  guard !handle.didEmitProcessExit else {
    return
  }

  handle.didEmitProcessExit = true
  let report = handle.childExitReport ?? .unknown(source: .ghosttyCloseWithoutExitMetadata)
  processExitHandler?(handle.paneContentID, report)
}
```

- [ ] **Step 5: Wire a real Ghostty child-exit bridge when the package exposes one**

Run this discovery command:

```sh
rg -n "childExited|child_exited|ChildExited|exit_code|runtime_ms|timetime_ms" /Users/asyl/Documents/ghostty/macos /Users/asyl/Documents/ghostty/src IbudoTerminalRuntime
```

Expected: local Ghostty source shows `exit_code` and runtime fields. If the installed `libghostty-spm` Swift wrapper exposes a delegate or callback carrying child-exit `exitCode` and runtime milliseconds, call `adapter?.terminalDidReceiveChildExit(handle.paneContentID, exitCode:runtimeMilliseconds:)` from that delegate before close handling.

Accepted fallback: if the wrapper only exposes `terminalDidClose(processAlive:)`, do not infer from `terminalDidFinishCommand`. The adapter still improves diagnostics by emitting `.unknown(source: .ghosttyCloseWithoutExitMetadata)` instead of `.exited(code: 0)`.

- [ ] **Step 6: Run adapter tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-child-exit-ghostty-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterEmitsProcessExitOnlyOnce -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive
```

Expected: PASS. The fallback test proves Ibudo no longer reports false success when Ghostty close lacks exit metadata.

## Task 5: Update Remaining Tests And Run Focused Terminal Runtime Verification

**Files:**

- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Modify: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`

- [ ] **Step 1: Replace remaining handler type references**

Run:

```sh
rg -n "TerminalProcessExitStatus\\) -> Void|processExitHandler|emitProcessExit|TerminalProcessExitReport" IbudoTerminalRuntime Ibudo IbudoTests/TerminalRuntime
```

Expected: no `processExitHandler` property remains typed as `TerminalProcessExitStatus`. Plain test helpers may still accept `TerminalProcessExitStatus` only when they wrap it with `.statusOnly(...)`.

- [ ] **Step 2: Keep existing status tests readable**

Do not rewrite every existing `.exited(code: 0)` test. Keep status overloads in `RuntimeLaunchBootstrap` and `TerminalExitRouter` so existing tests continue to express the behavior they are asserting.

- [ ] **Step 3: Run focused terminal runtime tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-child-exit-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeRegistryTests -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests
```

Expected: PASS. These tests cover registry cleanup, shell-exit routing/activity metadata, Ghostty fallback reporting, and real child-exit report preservation through the adapter seam.

- [ ] **Step 4: Run a compile build**

Run:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-child-exit-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: BUILD SUCCEEDED.

## Completion Criteria

- `GhosttyTerminalRuntimeAdapter.terminalDidClose(processAlive: false)` no longer emits `.exited(code: 0)` unless a real child-exit report with code `0` was captured.
- Activity Events for exited terminals include `exit_status_source`.
- Activity Events include `exit_runtime_ms` only when a real runtime duration is available.
- Fallback close-without-metadata reports `exit_kind = unknown` and `exit_status_source = ghostty.close_without_exit_metadata`.
- Existing pane close, pane replacement, workspace-tab close, and registry cleanup behavior is unchanged.
- Focused terminal runtime tests pass with `-enableCodeCoverage NO`.

## Unresolved Assumptions

- The installed `libghostty-spm` wrapper may not expose `exit_code`/runtime child-exit metadata to Ibudo yet. The plan still removes the false success report by routing `.unknown(source: .ghosttyCloseWithoutExitMetadata)`.
- If a future wrapper exposes child-exit metadata under a different delegate name, use the same `terminalDidReceiveChildExit(_:exitCode:runtimeMilliseconds:)` adapter entry point and keep the fallback tests unchanged.
