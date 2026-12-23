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

  @Test func testGhosttySPMAdapterReportsSurfaceCreationFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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

  @Test func testGhosttyDelegateRoutesMetadataSignalsThroughAdapter() throws {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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

  @Test func testRepeatedHiddenReportsKeepTheSameSurfaceReleaseTimer() throws {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-ghostty-hidden")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd")
    )
    let handle = try #require(adapter.handles[paneID])

    adapter.setRenderingVisible(false, for: paneID)
    let timer = try #require(handle.hiddenSurfaceReleaseWorkItem)
    adapter.setRenderingVisible(false, for: paneID)
    adapter.setRenderingVisible(false, for: paneID)

    #expect(handle.hiddenSurfaceReleaseWorkItem === timer)
    #expect(!timer.isCancelled)
    #expect(!handle.view.isSurfaceReleased)

    timer.perform()
    #expect(handle.view.isSurfaceReleased)
    #expect(handle.hiddenSurfaceReleaseWorkItem == nil)

    // A repeated hidden report must not undo the release, and a visible one must restore it.
    adapter.setRenderingVisible(false, for: paneID)
    #expect(handle.hiddenSurfaceReleaseWorkItem == nil)
    adapter.setRenderingVisible(true, for: paneID)
    #expect(!handle.view.isSurfaceReleased)
  }

  @Test func testAHiddenSurfaceStaysWhileSomethingStillWritesIntoIt() throws {
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-ghostty-pasting")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd")
    )
    let handle = try #require(adapter.handles[paneID])
    var pasting = true
    adapter.keepsHiddenSurface = { _ in pasting }

    adapter.setRenderingVisible(false, for: paneID)
    try #require(handle.hiddenSurfaceReleaseWorkItem).perform()
    #expect(!handle.view.isSurfaceReleased)

    pasting = false
    try #require(handle.hiddenSurfaceReleaseWorkItem).perform()
    #expect(handle.view.isSurfaceReleased)
  }

  @Test func testVisibleReportRestoresSurfaceReleasedWhileLastReportWasVisible() throws {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-ghostty-visible")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd")
    )
    let handle = try #require(adapter.handles[paneID])

    adapter.setRenderingVisible(true, for: paneID)
    handle.view.releaseSurface()
    adapter.setRenderingVisible(true, for: paneID)

    #expect(!handle.view.isSurfaceReleased)
  }
}
