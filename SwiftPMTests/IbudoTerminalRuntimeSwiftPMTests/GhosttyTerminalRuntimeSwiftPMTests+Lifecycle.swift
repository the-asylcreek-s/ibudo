import AppKit
import Darwin
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension GhosttyTerminalRuntimeSPMTests {
  @Test func testGhosttySurfaceReadinessRetriesBeforeFailing() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForWindow),
      .waitForWindow
    )
    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForSize),
      .waitForSize
    )
    #expect(readiness.surfaceCreationAttemptCount == 0)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 1)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 2)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .fail(.terminalSurfaceCreationFailed)
    )
    #expect(readiness.surfaceCreationAttemptCount == 3)
  }

  @Test func testGhosttySurfaceReadinessStoresLatestRenderableResize() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 0, height: 200), scale: 2),
      .waitForSize
    )
    #expect(readiness.pendingResize == nil)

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

  @Test func testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 1)

    readiness.recordSurfaceAttached()

    #expect(readiness.surfaceCreationAttemptCount == 0)
    #expect(readiness.pendingResize == nil)
  }

  @Test func testGhosttySPMAdapterRequiresConfirmationWhenGhosttyPredicateRequiresIt() {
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
      #expect(prompt.id == "terminal-close-pane-ghostty")
      #expect(prompt.title == "Close Terminal?")
    default:
      Issue.record("Expected close confirmation for running Ghostty terminal")
    }
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(predicateRequests == [paneID])

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty")),
      .closed(paneID)
    )
    #expect(predicateRequests == [paneID, paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

  @Test
  func testGhosttySPMAdapterClosesRunningShellWithoutConfirmationWhenGhosttyPredicateAllowsIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { paneContentID, _ in
        predicateRequests.append(paneContentID)
        return false
      }
    )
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

    #expect(adapter.close(paneID, reason: .userRequested) == .closed(paneID))
    #expect(predicateRequests == [paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

  @Test func testGhosttySPMAdapterReportsSurfaceCreationFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")
    var lifecycleEvents: [(PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?)] = []
    adapter.lifecycleHandler = { paneContentID, state, failureCode in
      lifecycleEvents.append((paneContentID, state, failureCode))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )

    #expect(adapter.debugSnapshot(for: paneID)?.state == .failed)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == .terminalSurfaceCreationFailed)
    #expect(lifecycleEvents.count == 1)
    #expect(lifecycleEvents.first?.0 == paneID)
    #expect(lifecycleEvents.first?.1 == .failed)
    #expect(lifecycleEvents.first?.2 == .terminalSurfaceCreationFailed)
  }

  @Test func testGhosttySPMAdapterReturnsDiagnosticHostAfterSurfaceFailure() {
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
    let liveHost = adapter.hostView(for: paneID)
    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )
    let failedHost = adapter.hostView(for: paneID)

    #expect(failedHost !== liveHost)
    XCTAssertEqual(
      failedHost.accessibilityIdentifier(),
      "ibudo-ghostty-terminal-failed-pane-ghostty"
    )
    #expect((failedHost as? NSTextField)?.stringValue == "Terminal failed to start")
  }

  @Test func testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface() {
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

    #expect(adapter.debugSnapshot(for: paneID)?.state == .pendingSurface)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == nil)
    XCTAssertEqual(
      adapter.debugPendingSurfaceResize(for: paneID),
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

  @Test func testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata() {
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

    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
    )
  }

  @Test func testGhosttySPMAdapterReportsUnknownExitAfterConfirmedClose() {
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

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports == [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

  @Test func testGhosttySPMAdapterReportsUnknownExitAfterAliveCloseCallback() {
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
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports == [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

  @Test func testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose() {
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
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    #expect(reports.count == 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

  @Test func testGhosttySPMAdapterUsesChildExitMetadataReceivedAfterConfirmedClose() {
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

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    #expect(reports.count == 0)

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

  @Test func testGhosttySPMAdapterEmitsProcessExitOnlyOnce() {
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

    #expect(reports.count == 1)
    #expect(reports.first == .unknown(source: .ghosttyCloseWithoutExitMetadata))
  }

  @Test func testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive() {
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

    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
    #expect(reports == [])
  }

  @Test func testGhosttyDelegateRoutesMetadataSignalsThroughAdapter() throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-metadata")
    var signals: [(PaneContentID, TerminalMetadataSignal)] = []
    adapter.metadataHandler = { paneContentID, signal in
      signals.append((paneContentID, signal))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: ["SHELL": "/bin/bash"]
      )
    )

    let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
    let titleDelegate = try #require(terminalView.delegate as? any TerminalSurfaceTitleDelegate)
    let progressDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceProgressReportDelegate)
    let notificationDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceDesktopNotificationDelegate)
    let commandDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceCommandFinishedDelegate)
    signals.removeAll()

    titleDelegate.terminalDidChangeTitle("zsh")
    progressDelegate.terminalDidReportProgress(state: .set, percent: 42)
    notificationDelegate.terminalDidRequestDesktopNotification(title: "Build", body: "Done")
    commandDelegate.terminalDidFinishCommand(exitCode: 0, durationNanos: 99)

    XCTAssertEqual(
      signals.map(\.0),
      [paneID, paneID, paneID, paneID]
    )
    XCTAssertEqual(
      signals.map(\.1),
      [
        .title("zsh"),
        .progress(TerminalProgressMetadata(state: .set, percent: 42)),
        .desktopNotification(TerminalDesktopNotificationReport(title: "Build", body: "Done")),
        .commandFinished(TerminalCommandFinishedReport(exitCode: 0, durationNanos: 99)),
      ]
    )
  }
}
